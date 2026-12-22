module D = Runtime_account_declaration
module E = Toml_line_editor
module S = Runtime_schema

type change =
  | Table of string
  | Lane_candidate of
      { lane : string
      ; runtime : string
      }
  | Exact_lane_slot of
      { lane : string
      ; runtime : string
      }
  | Media_override of
      { key : string
      ; runtime : string
      }
  | Assignment of
      { keeper : string
      ; runtime : string
      }

type removed =
  { text : string
  ; changes : change list
  ; login_store : string option
  }

type error =
  | Unparsable of string
  | Unknown_account of string
  | Default_runtime of string
  | Lane_emptied of string
  | Exact_lane_emptied of string
  | Listed_in of string list
  | Unsupported_layout of string
  | Rejected of Runtime_toml.parse_error list
  | Line_edit_refused of E.refusal

open Result.Syntax

let error_message = function
  | Unparsable detail -> detail
  | Unknown_account id -> Printf.sprintf "%s is not an official-client provider" id
  | Default_runtime runtime ->
    Printf.sprintf "[runtime].default is %s; point it at another runtime first" runtime
  | Lane_emptied lane ->
    Printf.sprintf
      "lane %s has no other candidate; give it one or remove the lane first"
      lane
  | Exact_lane_emptied lane ->
    Printf.sprintf
      "exact-output lane %s has no other model to call; give it one or remove the lane first"
      lane
  | Listed_in lists ->
    Printf.sprintf "take the account out of %s first" (String.concat " and " lists)
  | Unsupported_layout detail -> detail
  | Line_edit_refused refusal -> E.refusal_message refusal
  | Rejected errors ->
    String.concat
      "; "
      (List.map
         (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message)
         errors)
;;

(* A table path as a header spells it, so a model id with a dot in it stays
   one segment. *)
let spell segments = String.concat "." (List.map E.render_key segments)

(* The standard tables the text opens, in file order. A header inside a
   multi-line string is data, not a table. *)
let table_paths text =
  let lines, _ = E.split_lines text in
  List.concat
    (List.map2
       (fun line structural ->
          match structural, E.header_of_line line with
          | true, Some (E.Table path) -> [ path ]
          | true, Some (E.Table_array _) | true, None | false, _ -> [])
       lines
       (E.structural_lines lines))
;;

let cannot_reach id what =
  Unsupported_layout
    (Printf.sprintf
       "%s of %s is not written as its own table, so it cannot be removed here; \
        remove %s with the editor"
       what
       id
       id)
;;

(* [path] and the tables under it that follow it. Every path under
   [providers.<id>] is asked for in turn, so a [credentials] table written
   apart from its provider goes too; one already removed with its parent
   answers [Table_absent] and is not listed twice. *)
let remove_tables text paths =
  List.fold_left
    (fun result path ->
       let* text, removed = result in
       match E.remove_table text ~path:(spell path) with
       | E.Table_removed text -> Ok (text, Table (spell path) :: removed)
       | E.Table_absent -> Ok (text, removed)
       | E.Table_removal_refused refusal -> Error (Line_edit_refused refusal))
    (Ok (text, []))
    paths
;;

let closed_edit result = Result.map_error (fun refusal -> Line_edit_refused refusal) result

let edit_list text ~table ~key ~values ~what =
  let path = spell table in
  if List.mem table (table_paths text)
  then E.edit_table_multiline_array text ~path ~key ~values |> closed_edit
  else
    Error
      (Unsupported_layout
         (Printf.sprintf
            "%s is not written as its own [%s] table, so it cannot be edited here; \
             edit it with the editor"
            what
            path))
;;

let rec fold_result f acc = function
  | [] -> Ok acc
  | x :: rest ->
    let* acc = f acc x in
    fold_result f acc rest
;;

(* The loader's layer parsers answer with the error record of their own
   module, which [Runtime_toml] declares again as its own type. *)
let rejected errors =
  Rejected
    (List.map
       (fun ({ path; message } : Runtime_toml_base.parse_error) ->
          ({ path; message } : Runtime_toml.parse_error))
       errors)
;;

(* The model ids the [models.<key>] table of [source] declares, read by the
   loader's own parser: a table with [efforts] declares one id per effort, and
   bindings name those ids. *)
let declared_model_ids source key =
  match Otoml.find_opt source Fun.id [ "models"; key ] with
  | None -> Ok []
  | Some table ->
    (match
       Runtime_toml_models.parse_models
         (Otoml.TomlTable [ "models", Otoml.TomlTable [ key, table ] ])
     with
     | Ok specs -> Ok (List.map (fun (spec : S.model_spec) -> spec.id) specs)
     | Error errors -> Error (rejected errors))
;;

(* Where the services and the steps of the file name the account. An account
   that answers because it is the only one of its service is named nowhere. *)
let lists_naming (config : S.config) id =
  let named accounts path =
    if List.mem id accounts
    then [ String.concat "." [ path; Runtime_toml_services.accounts_key ] ]
    else []
  in
  let of_service (service : S.service) =
    match service.accounts with
    | In_order accounts -> named accounts (Runtime_toml_services.service_path service.name)
    | Only _ | Nobody | Undecided _ -> []
  in
  let of_place (place, steps) =
    List.mapi
      (fun index ({ step; _ } : S.answered_step) ->
         named
           (Option.value step.accounts ~default:[])
           (Runtime_toml_orders.step_path place index))
      steps
    |> List.concat
  in
  List.concat_map of_service config.orders.services
  @ List.concat_map of_place (S.steps_by_place config)
;;

let login_store_of (provider : S.provider) =
  match provider.account_home, provider.credentials with
  | Some home, _ -> Some home
  | None, Some (S.File path) -> Some path
  | None, (Some (S.Env _ | S.Inline _) | None) -> None
;;

let remove text ~id =
  let* declaration =
    match D.parse text with
    | Ok declaration -> Ok declaration
    | Error (D.Unparsable detail) -> Error (Unparsable ("runtime.toml does not parse: " ^ detail))
    | Error
        (( D.Unknown_base _ | D.Nothing_to_bind _ | D.Id_taken _ | D.Invalid_location _
         | D.Location_taken _ | D.Unsupported_layout _ | D.Rejected _ ) as other) ->
      Error (Unparsable (D.error_message other))
  in
  let* () =
    if List.exists (fun (base : D.base) -> String.equal base.id id) (D.bases declaration)
    then Ok ()
    else Error (Unknown_account id)
  in
  let* config = Result.map_error (fun errors -> Rejected errors) (Runtime_toml.parse_string text) in
  let* provider =
    Option.to_result
      ~none:(cannot_reach id "the provider table")
      (List.find_opt (fun (p : S.provider) -> String.equal p.id id) config.providers)
  in
  let* () =
    match lists_naming config id with
    | [] -> Ok ()
    | _ :: _ as lists -> Error (Listed_in lists)
  in
  let own = List.filter (fun (b : S.binding) -> String.equal b.provider_id id) config.bindings in
  let runtimes = List.map S.binding_key own in
  let lane_ids = List.map (fun (lane : S.lane_decl) -> lane.id) config.lane_decls in
  (* Candidates and slots name runtimes. A default or an assignment names a
     lane first, so one spelled like a runtime of this account is still the
     lane's. *)
  let is_runtime r = List.mem r runtimes in
  let routes_here r = is_runtime r && not (List.mem r lane_ids) in
  let others = List.filter (fun r -> not (is_runtime r)) in
  let* () =
    match config.default_runtime_id with
    | Some r when routes_here r -> Error (Default_runtime r)
    | Some _ | None -> Ok ()
  in
  (* Steps hold no runtime ids to take out: a step whose only account goes
     keeps its place, and reading what is left refuses an order or a media seat
     nobody answers. *)
  let of_an_order (lane : S.lane_decl) =
    List.exists (fun (order : S.order) -> String.equal order.id lane.id) config.orders.declared
  in
  let lanes =
    List.filter_map
      (fun (lane : S.lane_decl) ->
         let named = S.lane_runtime_ids lane in
         match List.filter is_runtime named with
         | [] -> None
         | gone -> Some (lane, others named, gone))
      (List.filter (fun lane -> not (of_an_order lane)) config.lane_decls)
  in
  let* () =
    match List.find_opt (fun (_, kept, _) -> kept = []) lanes with
    | Some ((lane : S.lane_decl), _, _) -> Error (Lane_emptied lane.id)
    | None -> Ok ()
  in
  let exact_lanes =
    List.filter_map
      (fun (lane : S.exact_output_lane_decl) ->
         match S.models_of_job lane with
         | Steps _ | No_model -> None
         | Runtime_ids ids ->
           (match List.filter is_runtime ids with
            | [] -> None
            | _ :: _ as gone -> Some (lane, others ids, gone)))
      config.exact_output_lane_decls
  in
  let* () =
    match List.find_opt (fun ((lane : S.exact_output_lane_decl), slots, _) -> lane.enabled && slots = []) exact_lanes with
    | Some ((lane : S.exact_output_lane_decl), _, _) ->
      Error (Exact_lane_emptied (S.exact_lane_key lane.owner))
    | None -> Ok ()
  in
  let media_gone =
    List.filter_map
      (fun seat ->
         match S.models_of_seat config.media seat with
         | Steps _ | No_model -> None
         | Runtime_ids ids ->
           List.find_opt is_runtime ids |> Option.map (fun id -> S.media_seat_key seat, id))
      S.all_of_media_seat
  in
  let assignments = List.filter (fun (_, r) -> routes_here r) config.keeper_assignments in
  (* Only explicit bindings have source tables to remove. A model-set's
     bindings disappear with its provider, while its shared declaration and
     model specifications remain for the other providers. Read the source
     keys rather than guessing whether a missing header was generated: an
     explicit inline or dotted binding still has to be refused below. *)
  let* source =
    Otoml.Parser.from_string_result text
    |> Result.map_error (fun detail -> Unparsable ("runtime.toml does not parse: " ^ detail))
  in
  let* binding_paths =
    match Otoml.find_opt source Fun.id [ id ] with
    | None -> Ok []
    | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
      Ok (List.map (fun (model_id, _) -> [ id; model_id ]) entries)
    | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlFloat _)
    | Some (Otoml.TomlBoolean _) | Some (Otoml.TomlOffsetDateTime _)
    | Some (Otoml.TomlLocalDateTime _) | Some (Otoml.TomlLocalDate _)
    | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _) | Some (Otoml.TomlTableArray _) -> Error (cannot_reach id "the binding table")
  in
  (* A model table goes with the account when a binding of the account names
     one of its ids and nothing else names any: no binding of another
     provider and no model set. Only a table written under its own header is
     reachable; any other stays, as every model table did before. *)
  let* sets =
    Runtime_toml_bindings.parse_model_sets
      ~declared_models:(List.map (fun (spec : S.model_spec) -> spec.id) config.models)
      source
    |> Result.map_error rejected
  in
  (* A runtime a step made has its model in the step, not in a table. *)
  let from_table (b : S.binding) = Option.is_none b.spec in
  let own_ids = List.map (fun (b : S.binding) -> b.model_id) (List.filter from_table own) in
  let other_ids =
    List.filter_map
      (fun (b : S.binding) -> if String.equal b.provider_id id then None else Some b.model_id)
      (List.filter from_table config.bindings)
    @ List.concat_map snd sets
  in
  let* model_tables =
    fold_result
      (fun tables key ->
         let* ids = declared_model_ids source key in
         let names_one_of named = List.exists (fun model_id -> List.mem model_id ids) named in
         if names_one_of own_ids && not (names_one_of other_ids)
         then Ok (tables @ [ key, ids ])
         else Ok tables)
      []
      (List.filter_map
         (function
           | [ "models"; key ] -> Some key
           | _ -> None)
         (table_paths text))
  in
  let provider_paths =
    List.filter (List_util.is_prefix ~equal:String.equal [ "providers"; id ]) (table_paths text)
  in
  let* () =
    if provider_paths = [] then Error (cannot_reach id "the provider table") else Ok ()
  in
  let* edited, removed_provider = remove_tables text provider_paths in
  let* edited, removed_bindings =
    fold_result
      (fun (text, removed) path ->
         match E.remove_table text ~path:(spell path) with
         | E.Table_removed text -> Ok (text, Table (spell path) :: removed)
         | E.Table_absent -> Error (cannot_reach id ("binding " ^ spell path))
         | E.Table_removal_refused refusal -> Error (Line_edit_refused refusal))
      (edited, [])
      binding_paths
  in
  let* edited, removed_models =
    remove_tables
      edited
      (List.concat_map
         (fun (key, _) ->
            List.filter
              (List_util.is_prefix ~equal:String.equal [ "models"; key ])
              (table_paths edited))
         model_tables)
  in
  let* edited =
    fold_result
      (fun text ((lane : S.lane_decl), kept, _) ->
         edit_list text ~table:[ "runtime"; "lanes"; lane.id ] ~key:"candidates" ~values:kept
           ~what:("lane " ^ lane.id))
      edited
      lanes
  in
  let* edited =
    fold_result
      (fun text ((lane : S.exact_output_lane_decl), slots, _) ->
         let table = S.exact_lane_table_path lane.owner in
         let what = "exact-output lane " ^ S.exact_lane_key lane.owner in
         if slots = lane.slot_ids then Ok text
         else edit_list text ~table ~key:Runtime_schema.exact_lane_slots_key ~values:slots ~what)
      edited
      exact_lanes
  in
  let* edited =
    if media_gone = [] then Ok edited
    else if List.mem [ "runtime"; "media" ] (table_paths edited)
    then
      fold_result
        (fun text (key, _) ->
           E.edit_table_scalar text ~path:"runtime.media" ~key ~value:None |> closed_edit)
        edited
        media_gone
    else
      Error
        (Unsupported_layout
           "[runtime.media] is not written as its own [runtime.media] table, so it cannot be \
            edited here; edit it with the editor")
  in
  let* edited =
    fold_result
      (fun text (keeper, _) ->
         Runtime_config_text.edit_runtime_assignment_text text
           ~keeper_name:keeper ~runtime_id:None
         |> Result.map_error (fun detail -> Unsupported_layout detail))
      edited
      assignments
  in
  let changes =
    List.rev removed_provider
    @ List.rev removed_bindings
    @ List.rev removed_models
    @ List.concat_map
        (fun ((lane : S.lane_decl), _, gone) ->
           List.map (fun runtime -> Lane_candidate { lane = lane.id; runtime }) gone)
        lanes
    @ List.concat_map
        (fun ((lane : S.exact_output_lane_decl), _, gone) ->
           List.map (fun runtime -> Exact_lane_slot { lane = S.exact_lane_key lane.owner; runtime }) gone)
        exact_lanes
    @ List.map (fun (key, runtime) -> Media_override { key; runtime }) media_gone
    @ List.map (fun (keeper, runtime) -> Assignment { keeper; runtime }) assignments
  in
  let* after = Result.map_error (fun errors -> Rejected errors) (Runtime_toml.parse_string edited) in
  let unanswered file =
    List.map
      (fun (job : S.exact_output_lane_decl) -> job.owner)
      (Runtime_toml_orders.unanswered_jobs file)
  in
  let waited owner = List.exists (S.equal_exact_lane_owner owner) (unanswered config) in
  let* () =
    match List.find_opt (fun owner -> not (waited owner)) (unanswered after) with
    | None -> Ok ()
    | Some owner -> Error (Exact_lane_emptied (S.exact_lane_key owner))
  in
  (* The saved configuration must match the original with exactly the
     changes described by the plan. *)
  let expected_lane (lane : S.lane_decl) =
    { lane with
      steps =
        List.map
          (fun (step : Runtime_lane.step) -> { step with runtime_ids = others step.runtime_ids })
          lane.steps
    }
  in
  let expected_exact (lane : S.exact_output_lane_decl) =
    let without_its_calls =
      List.map (fun (answered : S.answered_step) ->
        { answered with
          calls =
            List.filter
              (fun (call : S.step_call) -> not (String.equal call.account id))
              answered.calls
        })
    in
    { lane with
      slot_ids = others lane.slot_ids
    ; steps =
        (match lane.steps with
         | Own steps -> Own (without_its_calls steps)
         | Follows_default order ->
           Follows_default { order with steps = without_its_calls order.steps })
    }
  in
  (* A job that is off and has lost its last runtime id names no model, and one
     of those follows the default order where there is one. *)
  let is_expected (expected : S.exact_output_lane_decl) (found : S.exact_output_lane_decl) =
    let found =
      match S.models_of_job expected, found.steps with
      | No_model, Follows_default _ ->
        { found with steps = expected.steps; slot_ids = expected.slot_ids }
      | (No_model | Steps _ | Runtime_ids _), (Own _ | Follows_default _) -> found
    in
    S.equal_exact_output_lane_decl expected found
  in
  let expected_media =
    let kept seat runtime =
      if List.mem_assoc (S.media_seat_key seat) media_gone then None else runtime
    in
    { config.media with
      vision_reader = kept S.Reads_images config.media.vision_reader
    ; image_generator = kept S.Makes_images config.media.image_generator
    }
  in
  let kept_assignments = List.filter (fun (_, r) -> not (routes_here r)) config.keeper_assignments in
  let removed_ids = List.concat_map snd model_tables in
  let kept_models =
    List.filter (fun (spec : S.model_spec) -> not (List.mem spec.id removed_ids)) config.models
  in
  let as_expected =
    (not (List.exists (fun (p : S.provider) -> String.equal p.id id) after.providers))
    && List.length after.providers = List.length config.providers - 1
    && List.filter (fun (b : S.binding) -> not (String.equal b.provider_id id)) config.bindings
       = after.bindings
    && after.models = kept_models
    && after.default_runtime_id = config.default_runtime_id
    && Option.equal String.equal after.spare_lane_id config.spare_lane_id
    && List.equal S.equal_lane_decl (List.map expected_lane config.lane_decls) after.lane_decls
    && List.equal
         is_expected
         (List.map expected_exact config.exact_output_lane_decls)
         after.exact_output_lane_decls
    && S.equal_media_overrides after.media expected_media
    && after.keeper_assignments = kept_assignments
  in
  if as_expected
  then Ok { text = edited; changes; login_store = login_store_of provider }
  else
    Error
      (Unsupported_layout
         (Printf.sprintf
            "%s or something routing to it is written where this edit cannot reach; \
             remove %s with the editor"
            id
            id))
;;
