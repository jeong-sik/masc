open Runtime_toml_base

(* --- Reserved namespace detection --- *)

let reject_obsolete_top_level_namespaces (toml : Otoml.t)
  : (unit, parse_error list) result
  =
  let top_entries = Otoml.get_table toml in
  let errors =
    List.filter_map
      (fun namespace ->
         if List.mem_assoc namespace top_entries
         then
           Some
             { path = namespace
             ; message =
                 (Printf.sprintf
                    "obsolete top-level namespace %S is not supported"
                    namespace)
             }
         else None)
      obsolete_top_level_namespaces
  in
  if errors = [] then Ok () else Error errors
;;

(* --- Layer 3: Bindings from provider tables --- *)

(* [Otoml.t] is a 3rd-party closed variant with 12 value constructors;
   this parser only ever distinguishes "table-shaped" (TomlTable /
   TomlInlineTable) from everything else. Enumerating the other 10 once
   here satisfies warning 4 and means an [otoml] version bump that adds a
   value constructor breaks exactly this site rather than a dozen call
   sites. *)
let is_toml_table : Otoml.t -> bool = function
  | Otoml.TomlTable _ | Otoml.TomlInlineTable _ -> true
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTableArray _ -> false

let unknown_binding_keys ~path ~binding_keys entries =
  List.concat_map
    (fun (key, _) ->
       if List.mem key binding_keys
       then []
       else
         error
           (path ^ "." ^ key)
           (Printf.sprintf
              "unknown binding key %S; a model binding declares only %s"
              key
              (String.concat ", " binding_keys)))
    entries
;;

let validate_provider_slug ~path slug =
  if slug = ""
  then Error (error path "provider slug must not be empty")
  else (
    let len = String.length slug in
    let rec check i =
      if i >= len
      then Ok ()
      else (
        let code = Char.code slug.[i] in
        if code <= 0x20 || code = 0x7f
        then
          Error
            (error path
               (Printf.sprintf
                  "provider slug %S must not contain whitespace or control characters"
                  slug))
        else check (i + 1))
    in
    check 0)
;;

let provider_only_key = "provider-only"
let provider_ignore_key = "provider-ignore"

let validate_provider_slug_list ~path ~key = function
  | None -> Ok []
  | Some [] ->
    Error
      (error (path ^ "." ^ key)
         (Printf.sprintf "%s must not be empty; omit the key to leave routing unfiltered" key))
  | Some slugs ->
    let field_path = path ^ "." ^ key in
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | slug :: rest ->
        (match validate_provider_slug ~path:field_path slug with
         | Error _ as err -> err
         | Ok () ->
           let norm = String.lowercase_ascii slug in
           if List.mem norm seen
           then
             Error
               (error field_path
                  (Printf.sprintf "%s must not contain duplicate provider slug %S" key slug))
           else loop (norm :: seen) (slug :: acc) rest)
    in
    loop [] [] slugs
;;

let parse_effort_string ~(path : string) ~(key : string) (raw : string)
  : (Llm_provider.Reasoning_effort.t, parse_error list) result
  =
  match Llm_provider.Reasoning_effort.of_string raw with
  | Some effort -> Ok effort
  | None ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf
            "%s %S is not a known effort; expected one of %s"
            key
            raw
            Llm_provider.Reasoning_effort.values_for_log))
;;

let parse_effort_list ~(path : string) ~(key : string) (raw_values : string list)
  : (Llm_provider.Reasoning_effort.t list, parse_error list) result
  =
  match raw_values with
  | [] -> Error (error (path ^ "." ^ key) (Printf.sprintf "%s must not be empty" key))
  | _ ->
    let rec loop seen acc = function
      | [] -> Ok (List.rev acc)
      | raw :: rest ->
        (match parse_effort_string ~path ~key raw with
         | Error _ as err -> err
         | Ok effort ->
           if List.exists (Llm_provider.Reasoning_effort.equal effort) seen
           then
             Error
               (error
                  (path ^ "." ^ key)
                  (Printf.sprintf
                     "%s must not repeat effort %S"
                     key
                     (Llm_provider.Reasoning_effort.to_string effort)))
           else loop (effort :: seen) (effort :: acc) rest)
    in
    loop [] [] raw_values
;;

module Pool = Runtime_schema.Antigravity_pool

let parse_binding_row ~(path : string) ~(table_key : string option) (provider_id : string) (model_id : string) (tbl : Otoml.t)
  : (Runtime_schema.binding list, parse_error list) result
  =
  (* The keys a binding declares are the keys this function reads: every read
     below goes through these two readers, which note the key. Anything else
     under [<provider>.<model>] is refused, a nested table included -- a
     misspelled [max-concurent] would otherwise load as a binding without
     the cap the operator meant to declare. So every read below stays
     unconditional and bound before the check at the top of the [let*] chain:
     a read placed after it, or only in one branch, would refuse its own key. *)
  let read_keys = ref [] in
  let typed_find kind path tbl key getter =
    read_keys := key :: !read_keys;
    typed_find kind path tbl key getter
  in
  let typed_find_or kind path tbl key getter ~default =
    Result.map (Option.value ~default) (typed_find kind path tbl key getter)
  in
  (* [max-concurrent] is an explicit operator override, not a required binding
     property. Absence means "no static client-side cap", and it also means no
     endpoint admission at all: [Provider_admission] holds a permit only for
     a binding that declares this key, so an undeclared binding dispatches
     straight out, and its provider's [admission-priority-run-limit] does not
     reach it. What remains for it is live health/backoff and whatever the
     provider itself refuses with (e.g. HTTP 429): this side stops sending
     only once the other side says no.

     Whether HTTP bindings should be required to declare it is open; the
     measurements are on #25401.

     An explicit non-positive value is a configuration error: 0 was historically
     used as an omission sentinel, and negative values are meaningless. Reject
     them at load time rather than silently downgrading to "no cap". *)
  let enabled_result = typed_find "a boolean" path tbl "enabled" Otoml.get_boolean in
  let is_default_result = typed_find "a boolean" path tbl "is-default" Otoml.get_boolean in
  let wizard_default_result =
    typed_find "a boolean" path tbl "wizard-default" Otoml.get_boolean
  in
  let pool_result =
    match typed_find "a string" path tbl Pool.key Otoml.get_string with
    | Error errors -> Error errors
    | Ok None -> Ok None
    | Ok (Some raw) ->
      (match List.find_opt (fun pool -> String.equal (Pool.name pool) raw) Pool.all with
       | Some _ as pool -> Ok pool
       | None ->
         Error
           (error (path ^ "." ^ Pool.key)
              (Printf.sprintf "expected one of %s" (String.concat ", " (List.map Pool.name Pool.all)))))
  in
  let disable_parallel_tool_use_result =
    typed_find_or "a boolean" path tbl "disable-parallel-tool-use"
      Otoml.get_boolean ~default:false
  in
  (* Whether the provider can carry the declared lifetime is the runtime
     adapter's decision, which reads the catalog provider row. *)
  let cache_retention_result =
    match typed_find "a string" path tbl "cache-retention" Otoml.get_string with
    | Ok None -> Ok None
    | Ok (Some raw) ->
      (match Runtime_schema.cache_retention_of_string raw with
       | Some retention -> Ok (Some retention)
       | None ->
         Error
           (error
              (path ^ ".cache-retention")
              (Printf.sprintf
                 "cache-retention must be \"5m\", \"1h\", \"in_memory\", or \"24h\"; got %S"
                 raw)))
    | Error _ as e -> e
  in
  (* Upstream provider allow/deny lists (e.g. OpenRouter [provider.only] /
     [provider.ignore]). Intentionally binding-level only so each model binding
     declares its own vendor filter without provider-vs-binding precedence
     ambiguity, and intentionally excludes [order]/[sort] to preserve sticky
     routing. *)
  let provider_only_result =
    Result.bind
      (typed_find "an array of strings" path tbl provider_only_key
         (Otoml.get_array Otoml.get_string))
      (validate_provider_slug_list ~path ~key:provider_only_key)
  in
  let provider_ignore_result =
    Result.bind
      (typed_find "an array of strings" path tbl provider_ignore_key
         (Otoml.get_array Otoml.get_string))
      (validate_provider_slug_list ~path ~key:provider_ignore_key)
  in
  let max_context_result =
    let key = Runtime_number_key.(name Max_context) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok (Some n) when n <= 0 ->
      Error (error (path ^ "." ^ key) "max-context must be a positive integer")
    | (Ok (None) | Error _ | Ok (Some _)) as result -> result
  in
  let max_concurrent_result =
    let key = Runtime_number_key.(name Max_concurrent) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok None -> Ok None
    | Ok (Some n) when n > 0 -> Ok (Some n)
    | Ok (Some n) ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "max-concurrent must be a positive integer or omitted for no static cap; got %d"
              n))
    | Error _ as e -> e
  in
  (* Request-side output budget. AGENT_CORE omits the wire field when this is
     absent, so the provider's own default decides -- 65536 on ollama.com/v1,
     which is where a collapsed generation runs to. Positive or omitted: 0 would
     mean "ask for no output at all", which no caller wants and every envelope
     rejects differently. *)
  let max_tokens_result =
    let key = Runtime_number_key.(name Max_tokens) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok None -> Ok None
    | Ok (Some n) when n > 0 -> Ok (Some n)
    | Ok (Some n) ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "max-tokens must be a positive integer, or omitted to let the provider \
               apply its own default; got %d"
              n))
    | Error _ as e -> e
  in
  (* A price per million tokens: 0 for a model that costs nothing, never below. *)
  let price_result number =
    let key = Runtime_number_key.name number in
    match typed_find "a float" path tbl key Otoml.get_float with
    | Ok (Some value) when not (Float.is_finite value && value >= 0.0) ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf "%s must be a finite number of 0 or more; got %g" key value))
    | (Ok None | Error _ | Ok (Some _)) as result -> result
  in
  let price_input_result = price_result Runtime_number_key.Price_input in
  let price_output_result = price_result Runtime_number_key.Price_output in
  let keep_alive_result = typed_find "a string" path tbl "keep-alive" Otoml.get_string in
  let num_ctx_result =
    let key = Runtime_number_key.(name Num_ctx) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok (Some n) when n <= 0 ->
      Error (error (path ^ "." ^ key) (Printf.sprintf "num-ctx must be a positive integer; got %d" n))
    | (Ok None | Error _ | Ok (Some _)) as result -> result
  in
  let repeat_penalty_result =
    let key = Runtime_number_key.(name Repeat_penalty) in
    match typed_find "a float" path tbl key Otoml.get_float with
    | Ok (Some value) when Float.compare value 0.0 <= 0 ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "repeat-penalty must be greater than 0 (1.0 disables the penalty); got %g"
              value))
    | (Ok (None) | Error _ | Ok (Some _)) as other -> other
  in
  let repeat_last_n_result =
    let key = Runtime_number_key.(name Repeat_last_n) in
    match typed_find "an integer" path tbl key Otoml.get_integer with
    | Ok (Some value) when value < -1 ->
      Error
        (error
           (path ^ "." ^ key)
           (Printf.sprintf
              "repeat-last-n must be -1 (whole context), 0 (disabled), or a positive \
               window; got %d"
              value))
    | (Ok (None) | Error _ | Ok (Some _)) as other -> other
  in
  let return_progress_result =
    typed_find "a boolean" path tbl "return-progress" Otoml.get_boolean
  in
  let effort_result =
    match typed_find "a string" path tbl "effort" Otoml.get_string with
    | Ok None -> Ok None
    | Ok (Some raw) -> Result.map Option.some (parse_effort_string ~path ~key:"effort" raw)
    | Error _ as err -> err
  in
  let efforts_result =
    match typed_find "an array of strings" path tbl "efforts" (Otoml.get_array Otoml.get_string) with
    | Ok None -> Ok None
    | Ok (Some raw_list) ->
      Result.map Option.some (parse_effort_list ~path ~key:"efforts" raw_list)
    | Error _ as err -> err
  in
  let include_base_result =
    typed_find "a boolean" path tbl "include-base" Otoml.get_boolean
  in
  let ( let* ) = Result.bind in
  let* () =
    match
      unknown_binding_keys
        ~path
        ~binding_keys:(List.rev !read_keys)
        (Otoml.get_table tbl)
    with
    | [] -> Ok ()
    | errors -> Error errors
  in
  let* enabled_opt = enabled_result in
  let enabled = match enabled_opt with Some value -> value | None -> true in
  let* is_default_opt = is_default_result in
  let is_default = Option.value is_default_opt ~default:false (* DET-OK: fallback to false if omitted *) in
  let* wizard_default_opt = wizard_default_result in
  let* antigravity_quota_pool = pool_result in
  let wizard_default =
    Option.value wizard_default_opt ~default:false
    (* DET-OK: omitted means not selected for install wizard. *)
  in
  let* max_context = max_context_result in
  let* max_concurrent = max_concurrent_result in
  let* disable_parallel_tool_use = disable_parallel_tool_use_result in
  let* cache_retention = cache_retention_result in
  let* provider_only = provider_only_result in
  let* provider_ignore = provider_ignore_result in
  let* () =
    let ignored = List.map String.lowercase_ascii provider_ignore in
    match
      List.filter
        (fun slug -> List.mem (String.lowercase_ascii slug) ignored)
        provider_only
    with
    | [] -> Ok ()
    | clashes ->
      Error
        (error (path ^ ".provider-only")
           (Printf.sprintf
              "provider-only and provider-ignore must not overlap (conflict: %s)"
              (String.concat ", " clashes)))
  in
  let* max_tokens = max_tokens_result in
  let* price_input = price_input_result in
  let* price_output = price_output_result in
  let* keep_alive = keep_alive_result in
  let* num_ctx = num_ctx_result in
  let* repeat_penalty = repeat_penalty_result in
  let* repeat_last_n = repeat_last_n_result in
  let* return_progress = return_progress_result in
  let* effort = effort_result in
  let* efforts = efforts_result in
  let* include_base = include_base_result in
  let* () =
    match effort, efforts with
    | Some _, Some _ ->
      Error (error (path ^ ".efforts") "efforts cannot be declared alongside effort")
    | (Some _ | None), None | None, Some _ -> Ok ()
  in
  let* () =
    match include_base, efforts with
    | Some _, None ->
      Error (error (path ^ ".include-base") "include-base requires efforts to be declared")
    | (Some _ | None), Some _ | None, None -> Ok ()
  in
  let* () =
    match efforts, include_base with
    | Some _, (None | Some false) ->
      let errs =
        (if is_default
         then
           error
             (path ^ ".is-default")
             "is-default cannot be set on an efforts-expanded binding unless include-base = true"
         else [])
        @ (if wizard_default
           then
             error
               (path ^ ".wizard-default")
               "wizard-default cannot be set on an efforts-expanded binding unless include-base = true"
           else [])
      in
      if errs = [] then Ok () else Error errs
    | Some _, Some true | None, Some _ | None, None -> Ok ()
  in
  let base_binding : Runtime_schema.binding =
    { Runtime_schema.provider_id
    ; model_id
    ; table_key
    ; enabled
    ; is_default
    ; wizard_default
    ; antigravity_quota_pool
    ; max_context
    ; max_concurrent
    ; disable_parallel_tool_use
    ; cache_retention
    ; provider_only
    ; provider_ignore
    ; max_tokens
    ; price_input
    ; price_output
    ; keep_alive
    ; num_ctx
    ; repeat_penalty
    ; repeat_last_n
    ; return_progress
    ; effort
    ; spec = None
    }
  in
  match efforts with
  | None -> Ok [ base_binding ]
  | Some effort_list ->
    let expanded =
      List.map
        (fun e ->
           { base_binding with
             model_id = model_id ^ "-" ^ Llm_provider.Reasoning_effort.to_string e
           ; is_default = false
           ; wizard_default = false
           ; effort = Some e
           })
        effort_list
    in
    Ok (if Option.value include_base ~default:false then base_binding :: expanded else expanded)
;;

let parse_binding_fields ~table_key provider_id model_id tbl =
  let path = Runtime_binding_key.make ~provider_id ~model_id in
  parse_binding_row ~path ~table_key provider_id model_id tbl
;;

(* Parse one provider table ([<provider>.*]) into its bindings. Each direct
   sub-key is a model binding table. *)
let parse_provider_table (provider_id : string) (tbl : Otoml.t)
  : (Runtime_schema.binding list, parse_error list) result
  =
  let entries = Otoml.get_table tbl in
  match
    partition_results
      (List.map
         (fun (model_id, sub) ->
            let path = Runtime_binding_key.make ~provider_id ~model_id in
            if is_toml_table sub
            then parse_binding_fields ~table_key:(Some model_id) provider_id model_id sub
            else
              Error
                (error
                   path
                   (Printf.sprintf
                      "[%s] holds model bindings; %S must be a [%s] table"
                      provider_id
                      model_id
                      path)))
         entries)
  with
  | Error _ as err -> err
  | Ok binding_groups ->
    let bindings = List.concat binding_groups in
    let rec check_unique seen errs = function
      | [] -> if errs = [] then Ok bindings else Error (List.rev errs)
      | (b : Runtime_schema.binding) :: rest ->
        if List.mem b.model_id seen
        then
          let path = Runtime_schema.binding_key b in
          check_unique
            seen
            ({ path
             ; message =
                 Printf.sprintf
                   "duplicate binding %S after effort expansion"
                   path
             }
             :: errs)
            rest
        else check_unique (b.model_id :: seen) errs rest
    in
    check_unique [] [] bindings
;;

(* Top-level table names that own a binding group, taken from the [\[providers\]]
   keys as written rather than from successfully parsed providers: a malformed
   provider row must be reported as a provider error, not silently reclassify its
   bindings as some other namespace. *)
let declared_provider_ids (toml : Otoml.t) : string list =
  match Otoml.find_opt toml Fun.id [ Ns.(key Providers) ] with
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) -> List.map fst entries
  | Some (Otoml.TomlString _) | None | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> []
;;

(* Sets are source-level declarations, expanded into the same typed bindings
   as explicit tables. The runtime has one provider × model resolution path;
   account homes, credentials, quotas and overrides still belong to providers
   and bindings rather than being copied into model specifications. *)
let parse_model_set_entry ~(path : string) = function
  | Otoml.TomlString model -> Ok [ model ]
  | (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) as entry_tbl ->
    let unknown =
      List.concat_map
        (fun (k, _) ->
           if String.equal k "model" || String.equal k "efforts" then []
           else
             error
               (path ^ "." ^ k)
               (Printf.sprintf "unknown model set entry key %S; expected model and efforts" k))
        entries
    in
    let ( let* ) = Result.bind in
    let* () = if unknown = [] then Ok () else Error unknown in
    let* stem =
      match typed_find "a string" path entry_tbl "model" Otoml.get_string with
      | Error _ as err -> err
      | Ok None -> Error (error (path ^ ".model") "model is required")
      | Ok (Some s) -> Ok s
    in
    let* efforts =
      match typed_find "an array of strings" path entry_tbl "efforts"
              (Otoml.get_array Otoml.get_string) with
      | Error _ as err -> err
      | Ok None -> Error (error (path ^ ".efforts") "efforts is required")
      | Ok (Some raw_list) -> parse_effort_list ~path ~key:"efforts" raw_list
    in
    Ok
      (List.map
         (fun e -> stem ^ "-" ^ Llm_provider.Reasoning_effort.to_string e)
         efforts)
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
    Error
      (error
         path
         "model set entry must be a string model id or inline table { model = ..., efforts = [...] }")
;;

let parse_model_sets ~(declared_models : string list) (toml : Otoml.t)
  : ((string * string list) list, parse_error list) result
  =
  let namespace = Ns.(key Model_sets) in
  let parse_set (id, tbl) =
    let path = Ns.(path Model_sets) id in
    if not (is_toml_table tbl)
    then Error (error path "model set must be a TOML table")
    else (
      let unknown =
        List.concat_map
          (fun (key, _) ->
             if String.equal key "models" then []
             else error (path ^ "." ^ key) "unknown model set key; expected models")
          (Otoml.get_table tbl)
      in
      let models_result =
        match Otoml.find_opt tbl Fun.id [ "models" ] with
        | None -> Error (error (path ^ ".models") "models is required")
        | Some (Otoml.TomlArray items) ->
          Result.map List.concat
            (partition_results (List.map (parse_model_set_entry ~path:(path ^ ".models")) items))
        | Some
            ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
            | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
            | Otoml.TomlLocalTime _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
            | Otoml.TomlTableArray _ ) ->
          Error (error (path ^ ".models") "models must be an array")
      in
      match models_result with
      | Error errors -> Error (unknown @ errors)
      | Ok models ->
        let references =
          List.concat_map
            (fun model ->
               if List.mem model declared_models then []
               else error (path ^ ".models") (Printf.sprintf "unknown model %S" model))
            models
        in
        let duplicates =
          if List.length models = List.length (List.sort_uniq String.compare models)
          then []
          else error (path ^ ".models") "model ids must not repeat"
        in
        match unknown @ references @ duplicates with
        | [] -> Ok (id, models)
        | errors -> Error errors)
  in
  match Otoml.find_opt toml Fun.id [ namespace ] with
  | None -> Ok []
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    partition_results (List.map parse_set entries)
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
  | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
  | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _)
  | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error (error namespace "model_sets must be a TOML table")
;;

let parse_bindings ~(declared_models : string list) (toml : Otoml.t)
  : (Runtime_schema.binding list, parse_error list) result
  =
  let top_entries = Otoml.get_table toml in
  let declared = declared_provider_ids toml in
  let provider_tables =
    List.filter
      (fun (name, value) ->
        (not (is_reserved name)) && is_toml_table value && List.mem name declared)
      top_entries
  in
  let ( let* ) = Result.bind in
  let* sets = parse_model_sets ~declared_models toml in
  let* explicit =
    Result.map List.concat
      (partition_results
         (List.map
            (fun (provider_id, tbl) -> parse_provider_table provider_id tbl)
            provider_tables))
  in
  let provider_set_bindings provider_id =
    let path = Ns.(path Providers) provider_id in
    match Otoml.find_opt toml Fun.id [ Ns.(key Providers); provider_id ] with
    | None -> Ok []
    | Some tbl when is_toml_table tbl ->
      (match typed_find "a string" path tbl "model-set" Otoml.get_string with
       | Error errors -> Error errors
       | Ok None -> Ok []
       | Ok (Some name) ->
         (match List.assoc_opt name sets with
          | None ->
            Error (error (path ^ ".model-set") (Printf.sprintf "unknown model set %S" name))
          | Some models ->
            let missing =
              List.filter
                (fun model_id ->
                   not (List.exists (fun (binding : Runtime_schema.binding) ->
                     String.equal binding.provider_id provider_id
                     && String.equal binding.model_id model_id) explicit))
                models
            in
            Result.map List.concat
              (partition_results
                 (List.map
                    (fun model_id ->
                       parse_binding_fields ~table_key:None provider_id model_id (Otoml.TomlTable []))
                    missing))))
    | Some _ -> Ok [] (* parse_providers reports the malformed provider. *)
  in
  let* generated = partition_results (List.map provider_set_bindings declared) in
  Ok (explicit @ List.concat generated)
;;

(* Usage reports name a pool without enumerating its models. The same
   explicit API name can occur at different context sizes or efforts. *)
module Names = Map.Make (String)
module Drivers = Set.Make (String)

let api_models models =
  List.fold_left
    (fun names (m : Runtime_schema.model_spec) ->
       Names.add m.id (Runtime_acp_client.model_selection_of_string m.api_name) names)
    Names.empty models
;;

(* The API model a binding calls: its own spec's, else the row it names. *)
let api_model names (b : Runtime_schema.binding) =
  match b.spec with
  | Some spec -> Some (Runtime_acp_client.model_selection_of_string spec.api_name)
  | None -> Names.find_opt b.model_id names
;;

(* [repeat-penalty] and [repeat-last-n] are fields of Ollama's own
   [/api/chat] [options] object. No other request builder has a field to put
   them in, so on any other wire the declaration was accepted, dropped without
   a word, and the operator was left believing the knob was live -- while the
   repetition loop it exists to stop kept running.

   Probed 2026-08-25 against ollama.com/v1/chat/completions with
   deepseek-v4-flash:0731 at seed 7: repeat_penalty=1.15 returned 65 completion
   tokens against a 63-token baseline, so the OpenAI-compatible endpoint ignores
   the name rather than honouring it under a different one. That endpoint's own
   repetition controls are [frequency_penalty] / [presence_penalty], which are
   different functions of the token history and not this value under another
   spelling -- so there is nothing to translate to, and the declaration is
   refused rather than silently reinterpreted. *)
let ollama_only_refusals ~path (provider : Runtime_schema.provider) (binding : Runtime_schema.binding) =
  match provider.api_format with
  | Ollama_api -> []
  | ( Messages_api
    | Chat_completions_api
    | Gemini_api
    | Vertex_gemini_api
    | Codex_app_server_runtime
    | Claude_code_runtime
    | Acp_runtime ) as api_format ->
    let refuse key =
      error
        (path ^ "." ^ key)
        (Printf.sprintf
           "%s is an Ollama /api/chat option and provider %S speaks %s, whose \
            request has no field for it -- the value would be dropped without a \
            trace. Remove it, or bind this model to a provider declared with \
            protocol = \"ollama-http\"."
           key
           provider.id
           (Runtime_schema.show_api_format api_format))
    in
    let refused key = Option.fold ~none:[] ~some:(fun _ -> refuse key) in
    refused Runtime_number_key.(name Repeat_penalty) binding.repeat_penalty
    @ refused Runtime_number_key.(name Repeat_last_n) binding.repeat_last_n
;;

let pool_error (b : Runtime_schema.binding) detail =
  let key = Option.value ~default:b.model_id b.table_key in
  Error (error (String.concat "." [ b.provider_id; key; Pool.key ]) detail)
;;

let declared_pools (names : Runtime_acp_client.model_selection Names.t) bindings =
  let rec gather pools = function
    | [] -> Ok pools
    | (b : Runtime_schema.binding) :: rest ->
      match b.antigravity_quota_pool with
      | None -> gather pools rest
      | Some pool ->
        match api_model names b with
        | None -> pool_error b "no model declared for this binding"
        | Some Keep_cli_default -> pool_error b "the CLI default has no fixed model ID"
        | Some (Explicit_model name) ->
          (match Names.find_opt name pools with
           | Some prior when not (Pool.equal pool prior) ->
             pool_error b (Printf.sprintf "conflicting quota pools for API model %S" name)
           | Some _ -> gather pools rest
           | None -> gather (Names.add name pool pools) rest)
  in
  gather Names.empty bindings
;;

(* A pre-existing workspace may omit this field. The build's immutable
   declarations are the only defaults. Never cache workspace overrides. *)
let bundled_pools =
  let cached = Atomic.make None in
  let load () =
    let open Result.Syntax in
    let* doc =
      Shipped_runtime_toml.document ()
      |> Result.map_error (fun detail -> error "config/runtime.toml" detail)
    in
    let* models = Runtime_toml_models.parse_models doc in
    let declared_models = List.map (fun (m : Runtime_schema.model_spec) -> m.id) models in
    let* bindings = parse_bindings ~declared_models doc in
    declared_pools (api_models models) bindings
  in
  fun () ->
    match Atomic.get cached with
    | Some result -> result
    | None ->
      let result = load () in
      Atomic.set cached (Some result);
      result
;;

let resolve_antigravity_pools ~providers ~models bindings =
  let drivers =
    List.fold_left
      (fun ids (p : Runtime_schema.provider) ->
         match p.acp with
         | Some { driver = Antigravity; _ } -> Drivers.add p.id ids
         | Some { driver = Kimi_code | Mistral_vibe | Muse_code | Grok_build; _ }
         | None -> ids)
      Drivers.empty providers
  in
  let applies (b : Runtime_schema.binding) = Drivers.mem b.provider_id drivers in
  let invalid b = Option.is_some b.Runtime_schema.antigravity_quota_pool && not (applies b) in
  match List.find_opt invalid bindings with
  | Some binding -> pool_error binding "only the Antigravity ACP driver reports these pools"
  | None when Drivers.is_empty drivers -> Ok bindings
  | None ->
    let open Result.Syntax in
    let names = api_models models in
    let* declared = declared_pools names bindings in
    let* bundled = bundled_pools () in
    let pools = Names.union (fun _ local _ -> Some local) declared bundled in
    let resolve binding =
      if not (applies binding) then binding
      else
        match api_model names binding with
        | None | Some Keep_cli_default -> binding
        | Some (Explicit_model name) ->
          { binding with antigravity_quota_pool = Names.find_opt name pools }
    in
    Ok (List.map resolve bindings)
;;
