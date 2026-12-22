(** Declarative Runtime TOML parser.

    Parses layers 1-3 plus [[runtime].default] into a self-standing
    {!Runtime_schema.config}. Reserved top-level namespaces: providers,
    models, model_sets, runtime, web_search, exec (the [\[exec.ssh.endpoints.*\]] SSH
    endpoint registry, Phase 1 SSH lane spec §4.2). Dropped routing namespaces
    system, routes, and profiles are rejected rather than ignored. A top-level
    table whose name [\[providers\]] declares carries that provider's model
    bindings as sub-tables; every other top-level table belongs to a different
    parser and is left alone.

    Routing layers are intentionally NOT parsed (see {!Runtime_toml} mli):
    Layer 4 aliases, Layer 5 routes/system/profiles, and the
    strategy/cycle-policy/scoring tables are dropped from
    {!Runtime_schema}, so this parser neither reads nor populates them. *)

include Runtime_toml_base
include Runtime_toml_providers
include Runtime_toml_models
include Runtime_toml_registries
include Runtime_toml_bindings

(* --- Top-level parse --- *)

(* Extract the [Ok] payload from a parse result that the caller has
   just proven via the [all_errors = []] guard. The [Error _] branch
   is statically unreachable; reaching it indicates a refactor has
   desynchronized the collect site from the extraction site. Crash with
   [invalid_arg] rather than silently substituting an empty list,
   which would mask a corrupt config. *)
let extract_after_all_errors_guard ~label = function
  | Ok x -> x
  | Error _ ->
    invalid_arg
      (Printf.sprintf
         "runtime_toml.parse_toml: %s — guarded extraction reached Error branch; \
          collect/extract desync"
         label)
;;

(* [[runtime.assignments]] — keeper name → runtime id ["provider.model"]. The
   sole SSOT for keeper-to-runtime assignment. Each
   value must be a TOML string (an opaque runtime id resolved later against the
   binding list at {!Runtime.load_list}). A non-string value is a parse error,
   not a silent drop — an operator typo (e.g. an inline table) must fail loud
   rather than route the keeper to the default. *)
let parse_keeper_assignments (toml : Otoml.t)
  : ((string * string) list, parse_error list) result
  =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); "assignments" ] with
  | None -> Ok []
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    let oks, errs =
      List.partition_map
        (fun (keeper_name, value) ->
          match value with
          | Otoml.TomlString runtime_id -> Left (keeper_name, runtime_id)
          | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
          | Otoml.TomlTableArray _ -> Right
              { path = Ns.(path Runtime) ("assignments." ^ keeper_name)
              ; message = "keeper runtime assignment must be a string runtime id"
              })
        entries
    in
    if errs <> [] then Error errs else Ok oks
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) ->
    Error
      [ { path = Ns.(path Runtime) "assignments"
        ; message = "[runtime.assignments] must be a table of keeper = runtime-id"
        }
      ]
;;

type runtime_section =
  { default_runtime_id : string option
  ; spare_lane_id : string option
  ; media : Runtime_schema.media_overrides
  }

let empty_runtime_section =
  { default_runtime_id = None
  ; spare_lane_id = None
  ; media = Runtime_schema.empty_media_overrides
  }
;;

let parse_runtime_string_leaf ~path ~key ~names value =
  match value with
  | Otoml.TomlString value -> Ok value
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
    Error (error path (Printf.sprintf "%s must be a string %s" key names))
;;

(* A seat written as a table is a step, and [Runtime_toml_orders.expand] reads
   it. *)
let media_seat_runtime ~path tbl key =
  match Otoml.find_opt tbl Fun.id [ key ] with
  | Some (Otoml.TomlTable _ | Otoml.TomlInlineTable _) -> Ok None
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ )
  | None -> exact_non_empty_string_opt_field ~path tbl key
;;

let parse_runtime_media_table ~path tbl
  : (Runtime_schema.media_overrides, parse_error list) result
  =
  let allowed_keys = [ "vision_reader"; "image_generator" ] in
  match tbl with
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
    let unknown = unknown_table_keys ~path ~expected:allowed_keys entries in
    let vision_reader_res = media_seat_runtime ~path tbl "vision_reader" in
    let image_generator_res = media_seat_runtime ~path tbl "image_generator" in
    (match unknown, vision_reader_res, image_generator_res with
     | [], Ok vision_reader, Ok image_generator ->
       Ok { Runtime_schema.vision_reader; image_generator; steps = [] }
     | (_ :: _ as unknown_errs), Ok _, Ok _ -> Error unknown_errs
     | unknown_errs, Error e1, Ok _ -> Error (unknown_errs @ e1)
     | unknown_errs, Ok _, Error e2 -> Error (unknown_errs @ e2)
     | unknown_errs, Error e1, Error e2 -> Error (unknown_errs @ e1 @ e2))
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
    Error (error path "[runtime.media] must be a TOML table with optional vision_reader and image_generator keys")
;;

let parse_runtime_section (toml : Otoml.t) : (runtime_section, parse_error list) result =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime) ] with
  | None -> Ok empty_runtime_section
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    let section, errs =
      List.fold_left
        (fun (section, errs) (key, value) ->
           match key with
           | "default" ->
             (match
                parse_runtime_string_leaf ~path:(Ns.(key Runtime) ^ ".default") ~key
                  ~names:"runtime id" value
              with
              | Ok default_runtime_id ->
                { section with default_runtime_id = Some default_runtime_id }, errs
              | Error e -> section, errs @ e)
           | "spare" ->
             (match
                parse_runtime_string_leaf ~path:(Ns.(key Runtime) ^ ".spare") ~key
                  ~names:"lane id" value
              with
              | Ok spare_lane_id -> { section with spare_lane_id = Some spare_lane_id }, errs
              | Error e -> section, errs @ e)
           | "media_failover" ->
             ( section
             , errs
               @ error
                   (Ns.(key Runtime) ^ ".media_failover")
                   "media_failover was removed: vision and image generation capabilities \
                    are derived automatically from each runtime's model and transport. \
                    Remove media_failover from [runtime]; use optional [runtime.media] \
                    (vision_reader / image_generator) only to pin a non-default fallback runtime." )
           | "media" ->
             (match parse_runtime_media_table ~path:(Ns.(key Runtime) ^ ".media") value with
              | Ok media -> { section with media }, errs
              | Error e -> section, errs @ e)
           | "assignments" ->
             (* Parsed by [parse_keeper_assignments], including table-shape
                validation. It is still recognized here so a malformed scalar
                does not get reported as an unknown key first. *)
             section, errs
           | "lanes" ->
             (* Parsed by [parse_lanes] after the runtime section is shaped. *)
             section, errs
           | _
             when List.exists
                    (String.equal key)
                    [ Runtime_toml_orders.orders_key
                    ; Runtime_toml_orders.max_context_key
                    ; Runtime_toml_services.services_key
                    ] ->
             (* Parsed by [Runtime_toml_orders.expand], which needs the providers. *)
             section, errs
           | "exact_output_lanes" | "addon_exact_lanes" ->
             (* Parsed separately as raw AGENT_CORE target references. *)
             section, errs
           | _ when is_toml_table value ->
             (* [runtime.<profile>] tables are reserved for runtime profiles and
                intentionally ignored by this parser layer. *)
             section, errs
           | _ ->
             ( section
             , errs
               @ error
                   (Ns.(path Runtime) key)
                   (Printf.sprintf
                      "unknown [runtime] key %S; expected default, spare, max-context, \
                       [runtime.orders], [runtime.services], \
                       [runtime.media], [runtime.lanes], \
                       [runtime.exact_output_lanes], [runtime.addon_exact_lanes], \
                       [runtime.assignments], or a table-valued [runtime.<profile>]"
                      key) )
        )
        (empty_runtime_section, [])
        entries
    in
    if errs <> [] then Error errs else Ok section
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error (error (Ns.(key Runtime)) "[runtime] must be a TOML table")
;;

(* [\[runtime.lanes.<id>\]] — ordered failover candidate lists. Each lane is a
   table with [candidates] (required array of runtime ids) and optional [order]
   (["fixed"] default or ["spread_by_keeper"]). Candidate ids are resolved
   against materialized runtimes at load time, not here, so the parser returns
   declarations only.

   Unknown keys (such as the legacy [strategy] key dropped by the routing
   rebirth) fail the load instead of being silently ignored, matching the
   strict parsing contract of [parse_exact_output_lane] below. *)
let parse_lane ~(id : string) (tbl : Otoml.t)
  : (Runtime_schema.lane_decl, parse_error list) result
  =
  let path = Ns.(path Runtime) ("lanes." ^ id) in
  let unknown_key_errors =
    match tbl with
    | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      List.concat_map
        (fun (key, _) ->
           if String.equal key "candidates" || String.equal key "order"
           then []
           else
             error
               (path ^ "." ^ key)
               (Printf.sprintf
                  "unknown lane key %S; expected candidates or order \
                   (\"fixed\" | \"spread_by_keeper\")"
                  key))
        entries
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> []
  in
  let candidate_ids_result =
    match Otoml.find_opt tbl Fun.id [ "candidates" ] with
    | None -> Error (error (path ^ ".candidates") "lane candidates is required")
    | Some value ->
      (try Ok (Otoml.get_array Otoml.get_string value) with
       | Otoml.Type_error msg ->
         Error
           (error
              (path ^ ".candidates")
              (Printf.sprintf
                 "lane candidates must be an array of string runtime ids; got %s"
                 msg)))
  in
  let order_result =
    match Otoml.find_opt tbl Fun.id [ "order" ] with
    | None -> Ok Runtime_lane.Fixed
    | Some value ->
      (try
         let raw = Otoml.get_string value in
         match Runtime_lane.order_of_string raw with
         | Some order -> Ok order
         | None ->
           Error
             (error
                (path ^ ".order")
                (Printf.sprintf
                   "unknown lane order %S; expected \"fixed\" or \"spread_by_keeper\""
                   raw))
       with
       | Otoml.Type_error msg ->
         Error
           (error
              (path ^ ".order")
              (Printf.sprintf
                 "lane order must be a string (\"fixed\" or \"spread_by_keeper\"); got %s"
                 msg)))
  in
  match unknown_key_errors, candidate_ids_result, order_result with
  | [], Ok [], Ok _ -> Error (error path "lane must have at least one candidate")
  | [], Ok (_ :: _ as runtime_ids), Ok order ->
    Ok { Runtime_schema.id; steps = [ { Runtime_lane.runtime_ids; order } ] }
  | ([] | _ :: _), (Ok _ | Error _), (Ok _ | Error _) ->
    let candidate_errors =
      match candidate_ids_result with
      | Error e -> e
      | Ok [] -> error path "lane must have at least one candidate"
      | Ok (_ :: _) -> []
    in
    let order_errors =
      match order_result with
      | Error e -> e
      | Ok _ -> []
    in
    Error (unknown_key_errors @ candidate_errors @ order_errors)
;;

let parse_lanes (toml : Otoml.t) : (Runtime_schema.lane_decl list, parse_error list) result =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); "lanes" ] with
  | None -> Ok []
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    partition_results
      (List.map
         (fun (id, value) ->
            match value with
            | Otoml.TomlTable _ | Otoml.TomlInlineTable _ -> parse_lane ~id value
            | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
            | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
            | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error
                (error
                   (Ns.(path Runtime) ("lanes." ^ id))
                   "lane must be a table"))
         entries)
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) ->
    Error (error (Ns.(path Runtime) "lanes") "[runtime.lanes] must be a table of lane tables")
;;

let parse_exact_output_lane ~(owner : Runtime_schema.exact_lane_owner) (tbl : Otoml.t)
  : (Runtime_schema.exact_output_lane_decl, parse_error list) result
  =
  let ( let* ) = Result.bind in
  let path = Runtime_schema.exact_lane_table_name owner in
  let unknown_key_errors =
    match tbl with
    | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      List.concat_map
        (fun (key, _) ->
           if
             String.equal key "enabled"
             || String.equal key Runtime_toml_orders.steps_key
             || String.equal key Runtime_schema.exact_lane_slots_key
             || String.equal key "max_output_tokens"
             || String.equal key "thinking"
           then []
           else
             error
               (path ^ "." ^ key)
               (Printf.sprintf
                  "unknown exact-output lane key %S; expected enabled, steps, slots, \
                   max_output_tokens or thinking"
                  key))
        entries
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> []
  in
  (* A step names its model and says how it thinks, so a table that lists steps
     says neither beside them. [Runtime_toml_orders.expand] reads the steps. *)
  let has key = Option.is_some (Otoml.find_opt tbl Fun.id [ key ]) in
  let lists_steps = has Runtime_toml_orders.steps_key in
  let beside_steps key reason =
    if lists_steps && has key then error (path ^ "." ^ key) reason else []
  in
  let key_errors =
    unknown_key_errors
    @ beside_steps Runtime_schema.exact_lane_slots_key "the table lists steps; remove slots"
    @ beside_steps "thinking" "a step says itself how its model thinks; remove thinking"
  in
  let enabled_result = typed_find_or "a boolean" path tbl "enabled" Otoml.get_boolean ~default:true in
  let slots_result =
    match Otoml.find_opt tbl Fun.id [ Runtime_schema.exact_lane_slots_key ] with
    (* Absent reads as empty: an enabled lane is refused further down for
       having no slot, and a disabled one may keep none. *)
    | None -> Ok []
    | Some value ->
      (try Ok (Otoml.get_array Otoml.get_string value) with
       | Otoml.Type_error msg ->
         Error
           (error
              (path ^ ".slots")
              (Printf.sprintf
                 "exact-output lane slots must be an array of opaque strings; got %s"
                 msg)))
  in
  let max_output_tokens_result =
    match Otoml.find_opt tbl Fun.id [ "max_output_tokens" ] with
    | None -> Ok None
    | Some value ->
      (try
         let n = Otoml.get_integer value in
         if n <= 0
         then
           Error
             (error
                (path ^ ".max_output_tokens")
                (Printf.sprintf
                   "exact-output lane max_output_tokens must be a positive \
                    integer; got %d"
                   n))
         else Ok (Some n)
       with Otoml.Type_error msg ->
         Error
           (error
              (path ^ ".max_output_tokens")
              (Printf.sprintf
                 "exact-output lane max_output_tokens must be an integer; got %s"
                 msg)))
  in
  let thinking_result =
    match Otoml.find_opt tbl Fun.id [ "thinking" ] with
    | None -> Ok None
    | Some value ->
      (try Ok (Some (Otoml.get_boolean value)) with
       | Otoml.Type_error msg ->
         Error
           (error
              (path ^ ".thinking")
              (Printf.sprintf
                 "exact-output lane thinking must be true or false; got %s"
                 msg)))
  in
  let slots_result =
    match slots_result, max_output_tokens_result, thinking_result with
    | Error slot_errors, _, _ -> Error slot_errors
    | Ok _, Error budget_errors, _ -> Error budget_errors
    | Ok _, Ok _, Error thinking_errors -> Error thinking_errors
    | Ok slots, Ok max_output_tokens, Ok thinking -> Ok (slots, max_output_tokens, thinking)
  in
  let* enabled = enabled_result in
  let* () =
    match owner with
    | Runtime_schema.Builtin lane
      when not enabled && Standalone_lane.obligation lane = Standalone_lane.Required ->
      Error (error (path ^ ".enabled") "required exact-output lane cannot be disabled")
    (* An add-on lane is always Optional: no server start depends on it. *)
    | Runtime_schema.Builtin _ | Runtime_schema.Addon _ -> Ok ()
  in
  (* The Librarian keeps each HTTP slot's size fact for the output reserve
     its requests carry (RFC librarian-call-only-proposes §7.4). Without a
     declared reserve a request carries a provider default no lane value can
     name, so a fact could outlive a change of it. *)
  let reserve_required = function
    | Standalone_lane.Librarian_memory -> true
    | Standalone_lane.Librarian | Standalone_lane.Hitl_auto_judge
    | Standalone_lane.Board_attention | Standalone_lane.Verifier
    | Standalone_lane.Candle_appraiser | Standalone_lane.Workspace_memory_curator -> false
  in
  let* () =
    match owner, max_output_tokens_result with
    | Runtime_schema.Builtin lane, Ok None when enabled && reserve_required lane ->
      Error
        (error
           (path ^ ".max_output_tokens")
           (Printf.sprintf
              "%s must declare max_output_tokens: each slot's size fact holds for \
               that output reserve"
              (Standalone_lane.to_id lane)))
    | (Runtime_schema.Builtin _ | Runtime_schema.Addon _), (Ok _ | Error _) -> Ok ()
  in
  match key_errors, slots_result with
  | _ :: _, Error slot_errors -> Error (slot_errors @ key_errors)
  | _ :: _, Ok _ -> Error key_errors
  | [], (Error _ as error) -> error
  | [], Ok ([], _, _) when enabled && not lists_steps ->
    Error (error path "exact-output lane must list steps or at least one slot")
  | [], Ok (slot_ids, max_output_tokens, thinking) ->
    let rec validate position seen = function
      | [] ->
        Ok { Runtime_schema.owner; enabled; steps = []; slot_ids; max_output_tokens; thinking }
      | slot_id :: rest ->
        if String.equal (String.trim slot_id) ""
        then
          Error
            (error
               (path ^ ".slots")
               (Printf.sprintf "exact-output slot %d must not be blank" position))
        else if List.exists (String.equal slot_id) seen
        then
          Error
            (error
               (path ^ ".slots")
               (Printf.sprintf
                  "exact-output slot %d duplicates %S"
                  position
                  slot_id))
        else validate (position + 1) (slot_id :: seen) rest
    in
    validate 1 [] slot_ids
;;

let parse_exact_output_lanes (toml : Otoml.t)
  : (Runtime_schema.exact_output_lane_decl list, parse_error list) result
  =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); "exact_output_lanes" ] with
  | None -> Ok []
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    partition_results
      (List.map
         (fun (id, value) ->
            match value with
            (* A table under a name no lane has would parse, publish, and then
               never be read: the standalone-lane projection draws one row per
               [Standalone_lane.t], so a misspelt lane vanished from every
               surface while the real lane read as unconfigured. *)
            | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
              (match Standalone_lane.of_id id with
               | Some lane -> parse_exact_output_lane ~owner:(Runtime_schema.Builtin lane) value
               | None ->
                 Error
                   (error
                      (Ns.(path Runtime) ("exact_output_lanes." ^ id))
                      (Printf.sprintf
                         "unknown exact-output lane %S; expected one of %s"
                         id
                         (String.concat
                            ", "
                            (List.map Standalone_lane.to_id Standalone_lane.all)))))
            | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
            | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
            | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error
                (error
                   (Ns.(path Runtime) ("exact_output_lanes." ^ id))
                   "exact-output lane must be a table"))
         entries)
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) ->
    Error
      (error
         (Ns.(path Runtime) "exact_output_lanes")
         "[runtime.exact_output_lanes] must be a table of lane tables")
;;

(* [runtime.addon_exact_lanes.<declaration id>.<output>]: the operator binds
   slots to a Lane Add-on installation's named exact output. Each table takes
   the keys and rules of a built-in lane table. Declarations load after this
   file, so a pair no installation declares still loads; nothing is checked
   against them here. *)
let parse_addon_exact_output_lanes (toml : Otoml.t)
  : (Runtime_schema.exact_output_lane_decl list, parse_error list) result
  =
  let table_path = Ns.(path Runtime) "addon_exact_lanes" in
  let not_a_table path what = Error (error path (what ^ " must be a table")) in
  let parse_output declaration_id (output, value) =
    let path =
      String.concat "." [ table_path; Toml_line_editor.render_key declaration_id; Toml_line_editor.render_key output ]
    in
    match Runtime_schema.addon_lane ~declaration_id ~output with
    | Error message -> Error (error path message)
    | Ok lane ->
      match value with
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
        parse_exact_output_lane ~owner:(Runtime_schema.Addon lane) value
      | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
        not_a_table path "an add-on exact-output lane"
  in
  let parse_declaration (declaration_id, value) =
    let path = table_path ^ "." ^ Toml_line_editor.render_key declaration_id in
    match value with
    | _ when String.trim declaration_id = "" -> Error (error path "a declaration id must not be blank")
    | Otoml.TomlTable [] | Otoml.TomlInlineTable [] -> Error (error path "names no exact output")
    | Otoml.TomlTable outputs | Otoml.TomlInlineTable outputs ->
      partition_results (List.map (parse_output declaration_id) outputs)
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
      not_a_table path "a declaration's exact outputs"
  in
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); "addon_exact_lanes" ] with
  | None -> Ok []
  | Some (Otoml.TomlTable declarations | Otoml.TomlInlineTable declarations) ->
    partition_results (List.map parse_declaration declarations) |> Result.map List.concat
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) ->
    not_a_table table_path "[runtime.addon_exact_lanes]"
;;

(* What a binding table asks and its account's wire has no field for. A step of
   an order is asked the same where it is read. A binding whose provider is not
   declared is not judged here: those are dropped downstream by design, and
   naming them at this Gate would report the wrong defect. *)
let validate_ollama_only_binding_fields
      (providers : Runtime_schema.provider list)
      (bindings : Runtime_schema.binding list)
  : parse_error list
  =
  List.concat_map
    (fun (binding : Runtime_schema.binding) ->
       let provider =
         List.find_opt
           (fun (provider : Runtime_schema.provider) -> String.equal provider.id binding.provider_id)
           providers
       in
       match binding.spec, provider with
       | None, Some provider ->
         ollama_only_refusals ~path:(Runtime_schema.binding_key binding) provider binding
       | None, None | Some _, (Some _ | None) -> [])
    bindings
;;

let validate_acp_binding_efforts (config : Runtime_schema.config) =
  List.concat_map
    (fun (binding : Runtime_schema.binding) ->
       match binding.spec, Runtime_schema.provider_of_id config binding.provider_id,
             Runtime_schema.model_of_binding config binding with
       | None, Some { acp = Some options; _ }, Some model ->
         let effort = Runtime_binding_effort.declared binding model in
         (match Runtime_acp_client.validate_session_effort ~driver:options.driver effort with
          | Ok () -> []
          | Error detail -> error (Runtime_schema.binding_key binding) detail)
       | _ -> [])
    config.bindings
;;

(* [admission-priority-run-limit] orders the queue for an account's permits.
   Only an HTTP request admitted through [max-concurrent] waits in that
   queue: official-client runtimes run outside it, and a binding without
   [max-concurrent] is not admitted. A provider whose bindings cannot use
   the limit would carry a declaration that orders nothing, so it is refused
   here, naming the provider. *)
let validate_priority_run_limit_providers
      (providers : Runtime_schema.provider list)
      (bindings : Runtime_schema.binding list)
  : parse_error list
  =
  List.concat_map
    (fun (provider : Runtime_schema.provider) ->
       match provider.admission_priority_run_limit with
       | None -> []
       | Some limit ->
         let refuse reason =
           error
             (Ns.(path Providers) provider.id
              ^ "."
              ^ Runtime_schema.admission_priority_run_limit_key)
             (Printf.sprintf
                "%s = %d orders the permit queue of provider %S, but %s. Remove it, \
                 or declare it where requests wait for a permit."
                Runtime_schema.admission_priority_run_limit_key
                limit
                provider.id
                reason)
         in
         (match provider.api_format with
          | Runtime_schema.Codex_app_server_runtime
          | Runtime_schema.Claude_code_runtime
          | Runtime_schema.Acp_runtime ->
            refuse
              (Printf.sprintf
                 "%s runs as an official client outside account admission"
                 (Runtime_schema.show_api_format provider.api_format))
          | Runtime_schema.Messages_api
          | Runtime_schema.Chat_completions_api
          | Runtime_schema.Gemini_api
          | Runtime_schema.Vertex_gemini_api
          | Runtime_schema.Ollama_api ->
            if
              List.exists
                (fun (binding : Runtime_schema.binding) ->
                   String.equal binding.provider_id provider.id
                   && Option.is_some binding.max_concurrent)
                bindings
            then []
            else refuse "none of its bindings declares max-concurrent"))
    providers
;;

(* --- [typesafeai] --- *)

let typesafeai_keys =
  [ "enabled"
  ; "destinations"
  ; "board_attention"
  ; "board_attention_confidence_floor"
  ; "context_review"
  ; "skill_applicability"
  ; "workspace_memory_selection_enabled"
  ; "excluded_keepers"
  ]
;;

let typesafeai_destination_keys = [ "endpoint"; "model"; "api_key_env" ]

let result_errors = function
  | Ok _ -> []
  | Error errors -> errors
;;

(* {!parse_typesafeai} fills every key a workspace table leaves out from the
   table of the runtime.toml this build carries before any key is read, so a
   key still missing here is in neither file. *)
let typesafeai_missing ~(path : string) key =
  error
    (path ^ "." ^ key)
    (key ^ " is in neither this runtime.toml nor the one this masc build carries")
;;

let typesafeai_switch ~(path : string) (tbl : Otoml.t) key =
  match typed_find "a boolean" path tbl key Otoml.get_boolean with
  | Error errors -> Error errors
  | Ok None -> Error (typesafeai_missing ~path key)
  | Ok (Some value) -> Ok value
;;

(* A keeper name in [excluded_keepers]: a keeper is named by its directory
   name, so an empty name or one with whitespace names nothing and would
   exclude nothing while looking as if it did. Whether the name is a keeper of
   this base path is checked at boot, where the keepers are known. *)
let parse_typesafeai_excluded_keepers ~(path : string) (tbl : Otoml.t) =
  let key = "excluded_keepers" in
  match typed_find "an array of strings" path tbl key (Otoml.get_array Otoml.get_string) with
  | Error errors -> Error errors
  | Ok None -> Error (typesafeai_missing ~path key)
  | Ok (Some names) ->
    let bad =
      List.concat_map
        (fun name ->
           if String.trim name = "" || String.exists (fun c -> c = ' ' || c = '\t' || c = '\n' || c = '\r') name
           then
             error
               (path ^ "." ^ key)
               (Printf.sprintf "keeper name %S must be non-empty without whitespace" name)
           else [])
        names
    in
    if bad = [] then Ok names else Error bad
;;

(* One entry of [destinations]: the table naming where to post, which model
   to ask for, and which environment variable holds that server's key. Every
   field is required. [api_key_env] is a variable name, not a value, so it
   must look like one: non-empty, no whitespace. *)
let parse_typesafeai_destination ~(path : string) (entry : Otoml.t)
  : (Runtime_schema.typesafeai_destination, parse_error list) result
  =
  match entry with
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
    let unknown = unknown_table_keys ~path ~expected:typesafeai_destination_keys entries in
    let required key =
      match exact_non_empty_string_opt_field ~path entry key with
      | Ok (Some value) -> Ok value
      | Ok None -> Error (error (path ^ "." ^ key) (key ^ " is required"))
      | Error _ as error -> error
    in
    let endpoint = required "endpoint" in
    let model = required "model" in
    let api_key_env =
      match required "api_key_env" with
      | Ok name
        when String.exists (fun c -> c = ' ' || c = '\t' || c = '\n' || c = '\r') name ->
        Error
          (error
             (path ^ ".api_key_env")
             (Printf.sprintf
                "api_key_env %S must name an environment variable without whitespace"
                name))
      | (Ok _ | Error _) as other -> other
    in
    (match unknown, endpoint, model, api_key_env with
     | [], Ok endpoint, Ok model, Ok api_key_env ->
       Ok { Runtime_schema.endpoint; model; api_key_env }
     | ([] | _ :: _), (Ok _ | Error _), (Ok _ | Error _), (Ok _ | Error _) ->
       Error
         (unknown @ result_errors endpoint @ result_errors model @ result_errors api_key_env))
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> Error
      (error path "each destination must be a table with endpoint, model and api_key_env")
;;

(* [destinations]: every server asked, in order; the array must name at least
   one. The same server asked for the same model twice would be asked twice,
   so that pair is refused. *)
let parse_typesafeai_destinations ~(path : string) (tbl : Otoml.t)
  : ( Runtime_schema.typesafeai_destination * Runtime_schema.typesafeai_destination list
    , parse_error list )
    result
  =
  let key_path = path ^ ".destinations" in
  match Otoml.find_opt tbl Fun.id [ "destinations" ] with
  | None -> Error (typesafeai_missing ~path "destinations")
  (* An array of inline tables and [[typesafeai.destinations]] headers are the
     same list written two ways. *)
  | Some (Otoml.TomlArray entries | Otoml.TomlTableArray entries) ->
    let parsed =
      List.mapi
        (fun index entry ->
           parse_typesafeai_destination ~path:(Printf.sprintf "%s[%d]" key_path index) entry)
        entries
    in
    (match List.concat_map result_errors parsed, List.filter_map Result.to_option parsed with
     | [], first :: rest ->
       let same (a : Runtime_schema.typesafeai_destination) (b : Runtime_schema.typesafeai_destination) =
         String.equal a.endpoint b.endpoint && String.equal a.model b.model
       in
       let rec first_duplicate = function
         | [] -> None
         | destination :: later ->
           if List.exists (same destination) later then Some destination else first_duplicate later
       in
       (match first_duplicate (first :: rest) with
        | None -> Ok (first, rest)
        | Some duplicate ->
          Error
            (error
               key_path
               (Printf.sprintf
                  "destination %s (%s) is listed twice"
                  duplicate.endpoint
                  duplicate.model)))
     | [], [] ->
       Error
         (error
            key_path
            "destinations must name at least one server; leave the key out for the ones in \
             the runtime.toml this masc build carries")
     | errors, _ -> Error errors)
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) -> Error (error key_path "destinations must be an array of tables")
;;

(* [board_attention_confidence_floor] is a confidence Jev reports, so it is a
   number from 0 to 1. A value outside that range would settle every answer or
   none while looking like a floor. *)
let parse_typesafeai_confidence_floor ~(path : string) (tbl : Otoml.t) =
  let key = "board_attention_confidence_floor" in
  match typed_find "a float" path tbl key Otoml.get_float with
  | Error errors -> Error errors
  | Ok None -> Error (typesafeai_missing ~path key)
  | Ok (Some floor)
    when Float.is_nan floor || Float.compare floor 0.0 < 0 || Float.compare floor 1.0 > 0 ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf "must be a number from 0 to 1, got %g" floor))
  | Ok (Some floor) -> Ok floor
;;

(* The [typesafeai] table of the runtime.toml this masc build carries. *)
let shipped_typesafeai_entries ~(path : string) (shipped : unit -> (Otoml.t, string) result)
  : ((string * Otoml.t) list, parse_error list) result
  =
  let refuse detail = Error (error path ("the runtime.toml this masc build carries " ^ detail)) in
  match shipped () with
  | Error detail -> refuse ("cannot be read: " ^ detail)
  | Ok document ->
    (match Otoml.find_opt document Fun.id [ path ] with
     | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) -> Ok entries
     | None -> refuse "has no [typesafeai] table"
     | Some
         ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
       refuse "has a [typesafeai] that is not a table")
;;

(* Every key is read strictly, so a misspelt key is a load error rather than
   a switch that silently did nothing. *)
let parse_typesafeai_entries ~(path : string) (entries : (string * Otoml.t) list)
  : (Runtime_schema.typesafeai, parse_error list) result
  =
  let tbl = Otoml.TomlTable entries in
  let unknown = unknown_table_keys ~path ~expected:typesafeai_keys entries in
  let enabled = typesafeai_switch ~path tbl "enabled" in
  let destinations = parse_typesafeai_destinations ~path tbl in
  let board_attention = typesafeai_switch ~path tbl "board_attention" in
  let board_attention_confidence_floor = parse_typesafeai_confidence_floor ~path tbl in
  let context_review = typesafeai_switch ~path tbl "context_review" in
  let skill_applicability = typesafeai_switch ~path tbl "skill_applicability" in
  let excluded_keepers = parse_typesafeai_excluded_keepers ~path tbl in
  let workspace_memory_selection_enabled =
    typesafeai_switch ~path tbl "workspace_memory_selection_enabled"
  in
  (match
     ( unknown
     , enabled
     , destinations
     , board_attention
     , board_attention_confidence_floor
     , context_review
     , skill_applicability
     , workspace_memory_selection_enabled
     , excluded_keepers )
   with
   | ( []
     , Ok lane_enabled
     , Ok destinations
     , Ok board_attention
     , Ok board_attention_confidence_floor
     , Ok context_review
     , Ok skill_applicability
     , Ok workspace_memory_selection_enabled
     , Ok excluded_keepers ) ->
     Ok
       { Runtime_schema.lane_enabled
       ; destinations
       ; board_attention
       ; board_attention_confidence_floor
       ; context_review
       ; skill_applicability
       ; workspace_memory_selection_enabled
       ; excluded_keepers
       }
   | ( ([] | _ :: _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _)
     , (Ok _ | Error _) ) ->
     Error
       (unknown
        @ result_errors enabled
        @ result_errors destinations
        @ result_errors board_attention
        @ result_errors board_attention_confidence_floor
        @ result_errors context_review
        @ result_errors skill_applicability
        @ result_errors workspace_memory_selection_enabled
        @ result_errors excluded_keepers))
;;

(* [\[typesafeai\]] -- the TypeSafe AI lane; the key is not here. The code
   holds no value of its own: a workspace table names what it changes, and
   every key it leaves out -- or the whole table -- is read from the runtime.toml
   this build carries. That file is read only when a key is missing. *)
let parse_typesafeai ~(shipped : unit -> (Otoml.t, string) result) (toml : Otoml.t)
  : (Runtime_schema.typesafeai, parse_error list) result
  =
  let path = Ns.(key Typesafeai) in
  match Otoml.find_opt toml Fun.id [ path ] with
  | None -> Result.bind (shipped_typesafeai_entries ~path shipped) (parse_typesafeai_entries ~path)
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    let missing =
      List.filter (fun key -> not (List.mem_assoc key entries)) typesafeai_keys
    in
    (match missing with
     | [] -> parse_typesafeai_entries ~path entries
     | _ :: _ ->
       Result.bind (shipped_typesafeai_entries ~path shipped) (fun shipped_entries ->
         parse_typesafeai_entries
           ~path
           (entries @ List.filter (fun (key, _) -> List.mem key missing) shipped_entries)))
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error (error path "[typesafeai] must be a TOML table")
;;

let shipped_typesafeai () =
  let path = Ns.(key Typesafeai) in
  Result.bind
    (shipped_typesafeai_entries ~path Shipped_runtime_toml.document)
    (parse_typesafeai_entries ~path)
;;

(* An order walks as a lane does, so the two share one set of names: an
   assignment that names it has to mean one of them. *)
let with_order_lanes lanes (orders : Runtime_schema.orders) =
  let taken (order : Runtime_schema.order) =
    if List.exists (fun (lane : Runtime_schema.lane_decl) -> String.equal lane.id order.id) lanes
    then
      error
        (Ns.(path Runtime) (Runtime_toml_orders.orders_key ^ "." ^ order.id))
        "a lane of [runtime.lanes] has this name"
    else []
  in
  match List.concat_map taken orders.declared with
  | [] -> Ok (lanes @ List.map Runtime_schema.lane_of_order orders.declared)
  | errors -> Error errors
;;

let provider_of_binding providers (binding : Runtime_schema.binding) =
  List.find_opt
    (fun (provider : Runtime_schema.provider) -> String.equal provider.id binding.provider_id)
    providers
;;

(* The table of an account limits all of its runtimes, so a binding of that
   account may repeat the number and not state another. A number only a binding
   states holds for the runtimes that state it: on an HTTP account the steps
   would call past it. The seats of an official client are counted by account,
   whichever of its tables states them. *)
let account_limit_refusals providers ~made (declared : Runtime_schema.binding list) =
  let called (provider : Runtime_schema.provider) =
    List.exists
      (fun (binding : Runtime_schema.binding) -> String.equal binding.provider_id provider.id)
      made
  in
  let refusal (binding : Runtime_schema.binding) =
    match binding.max_concurrent, provider_of_binding providers binding with
    | None, _ | Some _, None -> []
    | Some stated, Some provider ->
      let key = Runtime_number_key.(name Max_concurrent) in
      let account = Ns.(path Providers) provider.id in
      let refuse reason =
        error
          (dotted [ provider.id; Option.value binding.table_key ~default:binding.model_id; key ])
          reason
      in
      (match provider.max_concurrent, Runtime_schema.service_of_provider provider with
       | Some limit, _ when Int.equal limit stated -> []
       | Some limit, _ ->
         refuse
           (Printf.sprintf
              "is %d, and [%s] limits the account to %d; keep the account's and remove this one"
              stated
              account
              limit)
       | None, Http _ when called provider ->
         refuse
           (Printf.sprintf
              "limits this runtime only, and a step calls the account too; state %s = %d at [%s] \
               instead"
              key
              stated
              account)
       | None, (Http _ | Claude_code | Codex | Acp _) -> [])
  in
  List.concat_map refusal declared
;;

let with_account_limit providers (binding : Runtime_schema.binding) =
  match binding.max_concurrent with
  | Some _ -> binding
  | None ->
    { binding with
      max_concurrent =
        Option.bind
          (provider_of_binding providers binding)
          (fun (provider : Runtime_schema.provider) -> provider.max_concurrent)
    }
;;

let parse_table ~home (toml : Otoml.t) : (Runtime_schema.config, parse_error list) result =
  let obsolete_namespaces_result = reject_obsolete_top_level_namespaces toml in
  let providers_result = parse_providers ~home toml in
  let models_result = parse_models toml in
  let media_readers_result = Runtime_toml_media_readers.parse_media_readers toml in
  let runtime_section_result = parse_runtime_section toml in
  let assignments_result = parse_keeper_assignments toml in
  let declared_models =
    match models_result with
    | Ok models -> List.map (fun (m : Runtime_schema.model_spec) -> m.id) models
    | Error _ -> []
  in
  let bindings_result = parse_bindings ~declared_models toml in
  let lanes_result = parse_lanes toml in
  let exact_output_lanes_result =
    match parse_exact_output_lanes toml, parse_addon_exact_output_lanes toml with
    | Ok builtin, Ok addon -> Ok (builtin @ addon)
    | Error errors, Ok _ | Ok _, Error errors -> Error errors
    | Error builtin, Error addon -> Error (builtin @ addon)
  in
  let exec_ssh_endpoints_result = parse_exec_endpoints toml in
  let egress_allowlists_result = parse_egress_allowlists toml in
  let lsp_servers_result = parse_lsp_servers toml in
  let typesafeai_result = parse_typesafeai ~shipped:Shipped_runtime_toml.document toml in
  let browser_result = Browser_configuration.parse toml
    |> Result.map_error (fun message -> error (Ns.key Ns.Browser) message) in
  let machines_result = Machine_configuration.parse toml
    |> Result.map_error (fun message -> error (Ns.key Ns.Machines) message) in
  let operator_keeper_readers_result = Runtime_keeper_readers.parse toml
    |> Result.map_error (fun message -> error (Ns.key Ns.Keeper_readers) message) in
  let errs = function Ok _ -> [] | Error errs -> errs in
  let all_errors =
    errs obsolete_namespaces_result
    @ errs providers_result
    @ errs models_result
    @ errs media_readers_result
    @ errs runtime_section_result
    @ errs assignments_result
    @ errs bindings_result
    @ errs lanes_result
    @ errs exact_output_lanes_result
    @ errs exec_ssh_endpoints_result
    @ errs egress_allowlists_result
    @ errs lsp_servers_result
    @ errs typesafeai_result
    @ errs browser_result
    @ errs machines_result
    @ errs operator_keeper_readers_result
  in
  if all_errors <> []
  then Error all_errors
  else (
    let providers =
      extract_after_all_errors_guard ~label:(Ns.(key Providers)) providers_result
    in
    let models = extract_after_all_errors_guard ~label:(Ns.(key Models)) models_result in
    let media_readers =
      extract_after_all_errors_guard ~label:(Ns.key Ns.Media_readers) media_readers_result
    in
    let keeper_assignments =
      extract_after_all_errors_guard ~label:"assignments" assignments_result
    in
    let bindings =
      extract_after_all_errors_guard ~label:"bindings" bindings_result
    in
    let runtime_section =
      extract_after_all_errors_guard ~label:(Ns.(key Runtime)) runtime_section_result
    in
    let lane_decls =
      extract_after_all_errors_guard ~label:"lanes" lanes_result
    in
    let exact_output_lane_decls =
      extract_after_all_errors_guard
        ~label:"exact_output_lanes"
        exact_output_lanes_result
    in
    let declared_exec_ssh_endpoints =
      extract_after_all_errors_guard
        ~label:"exec_ssh_endpoints"
        exec_ssh_endpoints_result
    in
    let exec_ssh_endpoints = List.map fst declared_exec_ssh_endpoints in
    let exec_ssh_endpoint_notes =
      List.filter_map
        (fun ((endpoint : Exec_ssh_endpoint.t), note) ->
           Option.map (fun note -> endpoint.name, note) note)
        declared_exec_ssh_endpoints
    in
    let egress_allowlists =
      extract_after_all_errors_guard ~label:"egress_allowlists" egress_allowlists_result
    in
    let lsp_servers =
      extract_after_all_errors_guard ~label:"lsp_servers" lsp_servers_result
    in
    let browser = extract_after_all_errors_guard ~label:(Ns.key Ns.Browser) browser_result in
    let machines = extract_after_all_errors_guard ~label:(Ns.key Ns.Machines) machines_result in
    let typesafeai = extract_after_all_errors_guard ~label:(Ns.(key Typesafeai)) typesafeai_result in
    let operator_keeper_readers =
      extract_after_all_errors_guard ~label:(Ns.key Ns.Keeper_readers) operator_keeper_readers_result
    in
    let ( let* ) = Result.bind in
    let* made =
      Runtime_toml_orders.expand
        ~providers
        ~declared_bindings:bindings
        ~jobs:exact_output_lane_decls
        ~media:runtime_section.media
        toml
    in
    let* lane_decls = with_order_lanes lane_decls made.orders in
    let* () = no_errors (account_limit_refusals providers ~made:made.bindings bindings) in
    let* bindings =
      bindings @ made.bindings
      |> List.map (with_account_limit providers)
      |> resolve_antigravity_pools ~providers ~models
    in
    let config =
      { Runtime_schema.providers
      ; models
      ; bindings
      ; default_runtime_id = runtime_section.default_runtime_id
      ; spare_lane_id = runtime_section.spare_lane_id
      ; keeper_assignments
      ; media = made.media
      ; media_readers
      ; orders = made.orders
      ; lane_decls
      ; exact_output_lane_decls = made.jobs
      ; exec_ssh_endpoints
      ; exec_ssh_endpoint_notes
      ; egress_allowlists
      ; lsp_servers
      ; typesafeai
      ; operator_keeper_readers
      ; browser
      ; machines
      }
    in
    (* Cross-table Gates: whether a declaration can take effect depends on
       another table -- a binding field on its provider's request builder, a
       provider's run limit on its bindings' permit queue. *)
    match
      validate_ollama_only_binding_fields providers bindings
      @ validate_priority_run_limit_providers providers bindings
      @ validate_acp_binding_efforts config
    with
    | _ :: _ as errors -> Error errors
    | [] -> Ok config)
;;

(* [home] is what a ["~/"] credential path expands under. It is the one thing
   outside the document that a config depends on, so it is an argument here
   and read from the environment by the entry points below. *)
let parse_document ~home = function
  | Otoml.TomlTable _ as toml -> parse_table ~home toml
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ->
      Error [{path="<parse>"; message="otoml returned a non-table document root"}]
;;

let parse_toml toml = parse_document ~home:(Env_config_core.home_dir_opt ()) toml

(* What one source text and one home come to. A syntax failure keeps what
   Otoml raised, because {!parse_string} and {!parse_file} word it
   differently. *)
type source_reading =
  | Interpreted of (Runtime_schema.config, parse_error list) result
  | Syntax_refused of (int * int) option * string
  | Duplicate_key_refused of string
  | Otoml_failed of string

let read_source ~home content =
  match Otoml.Parser.from_string content with
  | toml -> Interpreted (parse_document ~home toml)
  | exception Otoml.Parse_error (position, message) -> Syntax_refused (position, message)
  | exception Otoml.Duplicate_key message -> Duplicate_key_refused message
  | exception Failure message -> Otoml_failed message
;;

(* The reading of the source text last parsed. A running server parses the
   same runtime.toml again and again on the caller's domain, which is the
   main one: a [Remote_ssh] Keeper on every Execute call, the repository
   pulls reader on every refresh. One parse of a 74 KB runtime.toml took 12 to
   183 ms and allocated 16 MB ([Otoml.Parser.from_file] alone, 30 runs on a
   loaded host, 2026-11-11).

   A reading is a function of the text and the home, so the same text under
   the same home answers with the reading already made. Callers still read
   the file on each call, so an edit applies to the next one. A warning the
   parser logs for a value is logged when the text is parsed, not on each
   call that reuses the reading. *)
type kept_reading =
  { content : string
  ; home : string option
  ; reading : source_reading
  }

let last_reading : kept_reading option Atomic.t = Atomic.make None

let source_reading content =
  let home = Env_config_core.home_dir_opt () in
  match Atomic.get last_reading with
  | Some last
    when String.equal last.content content && Option.equal String.equal last.home home ->
    last.reading
  | Some _ | None ->
    let reading = read_source ~home content in
    Atomic.set last_reading (Some { content; home; reading });
    reading
;;

let parse_string (content : string) : (Runtime_schema.config, parse_error list) result =
  let unparsable message = Error [ { path = "<parse>"; message } ] in
  match source_reading content with
  | Interpreted result -> result
  | Syntax_refused (position, message) ->
    unparsable (Otoml.Parser.format_parse_error position message)
  | Duplicate_key_refused message -> unparsable message
  | Otoml_failed message -> unparsable (Printf.sprintf "otoml internal error: %s" message)
;;

(* The legacy keys this text still carries, dotted paths like
   ["models.gpt-5.max-prompt-bytes"], for a save to name in its warning.
   Read straight off the parsed TOML rather than threading a side channel
   through [parse_toml]: the keys are ignored there, and the reader that has
   to name them is the caller, which already holds the document. *)
let ignored_legacy_keys (content : string) : string list =
  match Otoml.Parser.from_string_result content with
  | Error _ -> []
  | Ok toml ->
    let entries_of = function
      | Otoml.TomlTable entries | Otoml.TomlInlineTable entries -> entries
      | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
      | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
      | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
      | Otoml.TomlTableArray _ -> []
    in
    let model_entries id =
      match Otoml.find_opt toml Fun.id [ "models"; id ] with
      | Some tbl -> entries_of tbl
      | None -> []
    in
    let models =
      match Otoml.find_opt toml Fun.id [ "models" ] with
      | Some tbl ->
        List.filter_map
          (fun (id, _) -> if id <> "" then Some id else None)
          (entries_of tbl)
      | None -> []
    in
    List.concat_map
      (fun id ->
         let caps =
           match List.assoc_opt "capabilities" (model_entries id) with
           | Some tbl -> entries_of tbl
           | None -> []
         in
         List.filter_map
           (fun (key, _) ->
              if List.mem key legacy_model_keys
              then Some (Printf.sprintf "models.%s.%s" id key)
              else if List.mem key legacy_model_capability_keys
              then Some (Printf.sprintf "models.%s.capabilities.%s" id key)
              else None)
           (model_entries id)
         @ List.filter_map
              (fun (key, _) ->
                 if List.mem key legacy_model_capability_keys
                 then Some (Printf.sprintf "models.%s.capabilities.%s" id key)
                 else None)
              caps)
      models
    |> List.sort_uniq String.compare
;;

(* A duplicate key and an Otoml failure leave as the exceptions
   [Otoml.Parser.from_file] raised for them. *)
let parse_file (path : string) : (Runtime_schema.config, parse_error list) result =
  match In_channel.with_open_bin path In_channel.input_all with
  | exception Sys_error message -> Error [ { path; message } ]
  | content ->
    (match source_reading content with
     | Interpreted result -> result
     | Syntax_refused (_, message) -> Error [ { path; message } ]
     | Duplicate_key_refused message -> raise (Otoml.Duplicate_key message)
     | Otoml_failed message -> failwith message)
;;
