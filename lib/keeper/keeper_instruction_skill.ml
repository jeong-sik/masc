let skill_tool_schema : Masc_domain.tool_schema = Tools.skill_schema
let skill_tool_name = skill_tool_schema.name
let skill_reference_input_schema = skill_tool_schema.input_schema

type resource_location =
  { source_root : string
  ; ownership_root : string
  ; directory : string
  ; resource_read_max_bytes : Skill_source_config.resource_read_max_bytes
  }

type instruction_skill =
  { reference : Skill_reference.t
  ; description : string
  ; body : string
  ; resource_location : resource_location option
  }

let instruction_skill ?resource_location ~reference ~description ~body () =
  { reference; description; body; resource_location }
;;

let instruction_skills_of_catalog skill_catalog =
  Keeper_skill_catalog.skills skill_catalog
  |> List.filter_map (fun (skill : Keeper_skill_catalog.skill) ->
       match skill.reference with
       | Some reference ->
         let resource_location =
           match skill.provenance with
           | Some
               { source_root = Some source_root
               ; marketplace_root
               ; resource_read_max_bytes = Some resource_read_max_bytes
               ; directory
               } ->
             let ownership_root = Option.value marketplace_root ~default:source_root in
             Some { source_root; ownership_root; directory; resource_read_max_bytes }
           | Some { source_root = None; _ }
           | Some { resource_read_max_bytes = None; _ }
           | None ->
             None
         in
         Some
           (instruction_skill
              ?resource_location
              ~reference
              ~description:skill.description
              ~body:skill.body
              ())
       | None -> None)
;;

(* A row is one line. A description that spans lines would leave its later
   lines under the row, and one of the shape "word: text" reads as a row of its
   own now that a row starts with a name. *)
let on_one_line text =
  String.split_on_char '\n' text
  |> List.map String.trim
  |> List.filter (fun line -> not (String.equal line ""))
  |> String.concat " "
;;

let instruction_skill_description
      ~(available_list : Skill_source_config.available_list)
      (instruction_skills : instruction_skill list)
  =
  let with_rows row =
    let listed =
      instruction_skills
      |> List.map row
      (* Only the rendered list belongs to the cache prefix. Keep the catalog
         and name resolution in source order, including ambiguous names. *)
      |> List.sort String.compare
      |> String.concat "\n"
    in
    skill_tool_schema.description ^ "\n\nAvailable:\n" ^ listed
  in
  let name (skill : instruction_skill) = skill.reference.identity.name in
  match available_list with
  | Deferred -> skill_tool_schema.description
  | Names -> with_rows name
  | Names_and_descriptions ->
    with_rows (fun skill -> Printf.sprintf "%s: %s" (name skill) (on_one_line skill.description))
;;

(* A typo must not put the entire inventory back into the next request.
   A stale pin still returns the matching reference, never unrelated rows. *)
let discovery_hint
      ~(available_list : Skill_source_config.available_list)
      (instruction_skills : instruction_skill list)
  =
  match available_list with
  | Deferred -> "Search for the task or name with keeper_capability_search."
  | Names | Names_and_descriptions ->
    let names =
      match instruction_skills with
      | [] -> "(none)"
      | skills ->
        String.concat
          ", "
          (List.map (fun (skill : instruction_skill) -> skill.reference.identity.name) skills)
    in
    "this keeper carries: " ^ names
;;

(* Each reference prints as the [identity] and [content_revision] a call
   passes, so a refusal that shows one can be copied into the next call. *)
(* The name as the caller wrote it. [%S] would print a name outside ASCII as
   decimal byte escapes. *)
let quoted_name name = Yojson.Safe.to_string (`String name)

let references_text (skills : instruction_skill list) =
  String.concat
    ", "
    (List.map
       (fun (skill : instruction_skill) ->
          Skill_reference.to_yojson skill.reference |> Yojson.Safe.to_string)
       skills)
;;

(* [name] identifies a Skill in the frozen catalog. The other fields narrow
   it: each one the call wrote is
   compared with the carried Skill's own, and one left out is not compared.

   The three parsers behind [Skill_reference.identity] and [content_revision]
   accept or refuse a string and never change it, so comparing the written
   string with the carried one is the same test as comparing parsed values; a
   string no parser accepts equals no carried value. *)
type skill_selector =
  { name : string
  ; source_id : string option
  ; package_id : string option
  ; content_revision : string option
  }

let selector_admits selector (skill : instruction_skill) =
  let identity = skill.reference.identity in
  let admits written carried =
    match written with
    | None -> true
    | Some value -> String.equal value carried
  in
  String.equal selector.name identity.name
  && admits selector.source_id (Skill_reference.identity_source_id_to_string identity)
  && admits selector.package_id (Skill_reference.identity_package_id_to_string identity)
  && admits
       selector.content_revision
       (Skill_reference.content_revision_to_string skill.reference.content_revision)
;;

let available_list_missing =
  Tool_bridge.Invalid_tool_schema
    { name = skill_tool_name
    ; detail =
        "Skills are listed but the turn's Skill snapshot has no accepted [skills] \
         table to say how to list them"
    }
;;

let listing ~available_list skills =
  match skills, available_list with
  | [], (Some _ | None) -> Ok None
  | _ :: _, Some available_list -> Ok (Some (available_list, skills))
  | _ :: _, None -> Error available_list_missing
;;

let instruction_skill_schema_tool
      ~available_list
      ~(instruction_skills : instruction_skill list)
  =
  Tool_bridge.agent_core_tool_of_masc_with_execution_env
    ~name:skill_tool_name
    ~description:(instruction_skill_description ~available_list instruction_skills)
    ~input_schema:skill_reference_input_schema
    (fun _ _ -> invalid_arg "schema-only instruction Skill tool cannot execute")
;;

type skill_input_error =
  | Invalid_skill_selector
  | Duplicate_resource_path
  | Invalid_resource_path of Skill_resource_path.error

let values_of fields field =
  List.filter_map
    (fun (key, value) -> if String.equal key field then Some value else None)
    fields
;;

let only_fields allowed fields =
  List.for_all (fun (key, _) -> List.exists (String.equal key) allowed) fields
;;

(* An optional string field: absent, or written once as a string. *)
let optional_string fields field =
  match values_of fields field with
  | [] -> Ok None
  | [ `String value ] -> Ok (Some value)
  | [ _ ] | _ :: _ :: _ -> Error Invalid_skill_selector
;;

let skill_selector_of_fields fields =
  let open Result.Syntax in
  match values_of fields "identity" with
  | [ `Assoc identity ] ->
    if
      not
        (only_fields [ "identity"; "content_revision"; "file" ] fields
         && only_fields [ "source_id"; "package_id"; "name" ] identity)
    then Error Invalid_skill_selector
    else
      let* name = optional_string identity "name" in
      let* source_id = optional_string identity "source_id" in
      let* package_id = optional_string identity "package_id" in
      let* content_revision = optional_string fields "content_revision" in
      (match name with
       | Some name -> Ok { name; source_id; package_id; content_revision }
       | None -> Error Invalid_skill_selector)
  | [] | [ _ ] | _ :: _ :: _ -> Error Invalid_skill_selector
;;

let skill_selector_and_resource_path input =
  match input with
  | `Assoc fields ->
    (match skill_selector_of_fields fields with
     | Error error -> Error error
     | Ok selector ->
       (match values_of fields "file" with
        | [] -> Ok (selector, None)
        | [ `String value ] ->
          Skill_resource_path.of_string value
          |> Result.map (fun resource_path -> selector, Some resource_path)
          |> Result.map_error (fun error -> Invalid_resource_path error)
        | [ _ ] -> Error (Invalid_resource_path Skill_resource_path.Empty)
        | _ :: _ :: _ -> Error Duplicate_resource_path))
  | _ -> Error Invalid_skill_selector
;;

type instruction_resource =
  | Resource_missing
  | Resource_too_large of
      { observed_bytes : int
      ; max_bytes : int
      }
  | Resource_loaded of string

let load_instruction_resource location relative_path =
  let skill_root = Filename.concat location.source_root location.directory in
  let path = Skill_resource_path.append_to ~root:skill_root relative_path in
  let max_bytes =
    Skill_source_config.resource_read_max_bytes_to_int location.resource_read_max_bytes
  in
  Fs_compat.load_owned_regular_file_prefix
    ~ownership_root:location.ownership_root
    ~max_bytes
    path
  |> Result.map (function
    | None -> Resource_missing
    | Some { Fs_compat.truncated = true; file_size; _ } ->
      Resource_too_large { observed_bytes = file_size; max_bytes }
    | Some { content; truncated = false; _ } -> Resource_loaded content)
;;

let emit_skill_read_telemetry ?keeper_name ~kind ~(reference : Skill_reference.t) ~bytes () =
  Otel_metric_store.inc_counter
    "masc_keeper_skill_reads_total"
    ~labels:
      [ "kind", kind
      ; "skill", reference.identity.name
      ]
    ();
  Log.Keeper.info
    ?keeper_name
    "keeper_skill read kind=%s skill=%s bytes=%d"
    kind
    reference.identity.name
    bytes
;;

(* Why a name the call wrote reads nothing. The carried list holds only what
   this turn can execute, so on its own every absent name reads the same. The
   row comes from the frozen capability surface: its availability tells a
   Skill outside the keeper's [skills] names selection from a name no source
   holds. *)
let uncarried_skill_text ~skill_row_for_name name =
  let named = quoted_name name in
  match skill_row_for_name name with
  | None -> Printf.sprintf "no Skill of the catalog is named %s" named
  | Some (row : Keeper_capability_surface.skill_capability) ->
    (match row.availability with
     | Keeper_capability_surface.Outside_skill_surface ->
       Printf.sprintf
         "a Skill named %s is in the catalog, but it is outside this keeper's \
          [skills] names selection"
         named
     | Keeper_capability_surface.Not_model_invocable ->
       Printf.sprintf
         "a Skill named %s is in the catalog and no [skills] names selection \
          excludes it, but this keeper's turn cannot execute it"
         named
     | Keeper_capability_surface.Invalid_definition ->
       Printf.sprintf
         "a Skill named %s is in the catalog, but its definition does not load"
         named
     | Keeper_capability_surface.Missing_configured_skill ->
       Printf.sprintf
         "this keeper's profile names a Skill %s that no source holds"
         named
     | Keeper_capability_surface.Denied_by_profile ->
       Printf.sprintf
         "a Skill named %s is in the catalog, but it is about tools that this keeper's \
          settings do not turn on"
         named
     | Keeper_capability_surface.Active
     | Keeper_capability_surface.Github_reader_not_ready _ ->
       Printf.sprintf "a Skill named %s is in the catalog, but it is not carried" named)
;;

let make_instruction_skill_tool
      ~(config : Workspace.config)
      ?keeper_name
      ?assess_applicability
      ?on_result
      ?(skill_row_for_name = fun _name -> None)
      ?(outside_selection_skills = [])
      ~available_list
      ~instruction_skills
      ()
  =
  let name = skill_tool_name in
  (* What a call can read: the listed Skills, then the catalog Skills this
     keeper's [skills] names selection leaves out. The selection decides what
     the Available list shows, not what an exact name reads (operator decision
     ask39b7dd56bddace29, #60628). The two lists never share a name: the
     selection is by name and the catalog holds one Skill per name. *)
  let readable_skills = instruction_skills @ outside_selection_skills in
  let listed (skill : instruction_skill) =
    List.exists (fun carried -> carried == skill) instruction_skills
  in
  let description = instruction_skill_description ~available_list instruction_skills in
  let observe handler execution_env input =
    let result = handler execution_env input in
    Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some result);
    Option.iter (fun callback -> callback ~input result) on_result;
    result
  in
  Tool_bridge.agent_core_tool_of_masc_with_execution_env
    ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
    ~base_path:config.base_path
    ~model_projection:(fun () -> Tool_output.default_model_projection)
    ~name
    ~description
    ~input_schema:skill_reference_input_schema
    (observe (fun execution_env input ->
       let start_time = Tool_timing.start () in
       match
         Tool_input_validation.validate_args
           ~schema:skill_reference_input_schema
           ~name
           ~args:input
           ()
       with
       | Error rejection -> rejection
       | Ok _ ->
         (match Agent_core.Tool.Execution_env.invocation execution_env with
          | None ->
            Tool_result.runtime_err
              ~tool_name:name
              ~start_time
              "keeper_skill execution requires Agent-Core invocation identity"
          | Some invocation ->
            (match skill_selector_and_resource_path input with
             | Error Invalid_skill_selector ->
               Tool_result.make_err
                 ~tool_name:name
                 ~class_:Tool_result.Workflow_rejection
                 ~start_time
                 (Printf.sprintf
                    "Pass the Skill name in identity.name. source_id, package_id and \
                     content_revision are optional strings. %s"
                    (discovery_hint ~available_list instruction_skills))
             | Error Duplicate_resource_path ->
               Tool_result.make_err
                 ~tool_name:name
                 ~class_:Tool_result.Workflow_rejection
                 ~start_time
                 "keeper_skill accepts at most one resource file"
             | Error (Invalid_resource_path error) ->
               Tool_result.make_err
                 ~tool_name:name
                 ~class_:Tool_result.Workflow_rejection
                 ~start_time
                 (Skill_resource_path.error_to_string error)
             | Ok (selector, resource_path) ->
               (match List.filter (selector_admits selector) readable_skills with
                | _ :: _ :: _ as admitted ->
                  Tool_result.make_err
                    ~tool_name:name
                    ~class_:Tool_result.Workflow_rejection
                    ~start_time
                    (Printf.sprintf
                       "this keeper carries more than one Skill that call names; call \
                        again with the identity and content_revision of one of: %s"
                       (references_text admitted))
                | [ skill ] ->
                  let reference = skill.reference in
                  let skill_tool_use_id =
                    Agent_core.Tool_contract.Invocation.tool_use_id invocation
                  in
                  let return_content ~kind ~wire_content ~is_body metadata =
                    (* Return the full skill body or resource without any arbitrary 16 KiB
                       refusal: when content exceeds the provider inline boundary,
                       [Tool_output.default_model_projection] offloads cleanly to a typed
                       structured blob handle with a 4 KiB head+tail preview. *)
                    let wire_content, metadata =
                      match is_body, assess_applicability with
                      | true, Some assess ->
                        let assessment = assess ~reference ~body:wire_content in
                        let advice =
                          let open Result.Syntax in
                          let* advice =
                            System_one_skill_applicability.model_advice assessment
                          in
                          match advice with
                          | None -> Ok None
                          | Some advice ->
                            Prompt_registry.render_prompt_template
                              Prompt_names.skill_applicability_projection
                              [ "advice", advice ]
                            |> Result.map (fun heading ->
                                 Some (String.trim heading ^ "\n" ^ wire_content))
                        in
                        let projected =
                          match advice with
                          | Ok (Some text) -> text
                          | Ok None | Error _ -> wire_content
                        in
                        let has_advice =
                          match advice with
                          | Ok (Some _) -> true
                          | Ok None | Error _ -> false
                        in
                        let metadata =
                          match advice with
                          | Error reason ->
                            ("applicability_projection_error", `String reason) :: metadata
                          | Ok _ -> metadata
                        in
                        let metadata =
                          ("skill_applicability", System_one_skill_applicability.to_yojson assessment)
                          :: ("applicability_advice_in_model_content", `Bool has_advice)
                          :: ( "applicability_projection"
                             , `String
                                 (match advice with
                                  | Error _ -> "unavailable"
                                  | Ok None -> "not_requested"
                                  | Ok (Some _) -> "inline") )
                          :: metadata
                        in
                        projected, metadata
                      | false, _ | true, None -> wire_content, metadata
                    in
                    emit_skill_read_telemetry
                      ?keeper_name
                      ~kind
                      ~reference
                      ~bytes:(String.length wire_content)
                      ();
                    Tool_result.make_ok
                      ~tool_name:name
                      ~start_time
                      ~data:(`String wire_content)
                      ~metadata:
                        (`Assoc
                           (("reference", Skill_reference.to_yojson reference)
                            :: ("skill_tool_use_id", `String skill_tool_use_id)
                            :: ("listed", `Bool (listed skill))
                            :: metadata))
                      ()
                  in
                  (match resource_path with
                   | None ->
                     return_content
                       ~kind:"skill_body"
                       ~wire_content:skill.body
                       ~is_body:true
                       [ "kind", `String "skill_body"
                       ; "bytes", `Int (String.length skill.body)
                       ; ( "sha256"
                         , `String (Agent_core_sha256.hex skill.body) )
                       ]
                   | Some relative_path ->
                     (match skill.resource_location with
                      | None ->
                        Tool_result.runtime_err
                          ~tool_name:name
                          ~start_time
                          "the frozen Skill snapshot has no resolved resource root"
                      | Some location ->
                        (match load_instruction_resource location relative_path with
                         | Error error ->
                           Tool_result.runtime_err
                             ~tool_name:name
                             ~start_time
                             (Fs_compat.owned_regular_file_read_error_to_string error)
                         | Ok Resource_missing ->
                           Tool_result.make_err
                             ~tool_name:name
                             ~class_:Tool_result.Workflow_rejection
                             ~start_time
                             (Printf.sprintf
                                "the Skill carries no resource %S"
                                (Skill_resource_path.to_string relative_path))
                         | Ok (Resource_too_large { observed_bytes; max_bytes }) ->
                           Tool_result.make_err
                             ~tool_name:name
                             ~class_:Tool_result.Workflow_rejection
                             ~start_time
                             ~data:
                               (`Assoc
                                  [ ( "skill_resource_error"
                                    , `Assoc
                                        [ "kind", `String "too_large"
                                        ; ( "file"
                                          , `String
                                              (Skill_resource_path.to_string relative_path) )
                                        ; "observed_bytes", `Int observed_bytes
                                        ; "max_bytes", `Int max_bytes
                                        ] )
                                  ])
                             (Printf.sprintf
                                "Skill resource too_large: observed_bytes=%d max_bytes=%d"
                                observed_bytes
                                max_bytes)
                         | Ok (Resource_loaded contents) ->
                           let relative_path_text =
                             Skill_resource_path.to_string relative_path
                           in
                           let sha256 =
                             Agent_core_sha256.hex contents
                           in
                           return_content
                             ~kind:"skill_resource"
                             ~wire_content:contents
                             ~is_body:false
                             [ "file", `String relative_path_text
                             ; "kind", `String "skill_resource"
                             ; "bytes", `Int (String.length contents)
                             ; "sha256", `String sha256
                             ])))
                | [] ->
                  Tool_result.make_err
                    ~tool_name:name
                    ~class_:Tool_result.Workflow_rejection
                    ~start_time
                    (match
                       List.filter
                         (fun (skill : instruction_skill) ->
                            String.equal skill.reference.identity.name selector.name)
                         readable_skills
                     with
                     | [] ->
                       Printf.sprintf
                         "%s; %s"
                         (uncarried_skill_text ~skill_row_for_name selector.name)
                         (discovery_hint ~available_list instruction_skills)
                     | _ :: _ as named when List.exists listed named ->
                       Printf.sprintf
                         "a Skill named %s is carried, and it does not have every \
                          field the call wrote. A field left out is not compared. \
                          Carried under that name: %s"
                         (quoted_name selector.name)
                         (references_text named)
                     (* Outside the Available list: readable by its exact name,
                        but not carried, so the refusal does not call it so. *)
                     | _ :: _ as named ->
                       Printf.sprintf
                         "a Skill named %s is not in this keeper's Available list \
                          but is read by its exact name, and it does not have every \
                          field the call wrote. A field left out is not compared. \
                          Readable under that name: %s"
                         (quoted_name selector.name)
                         (references_text named)))))))
;;
