type t =
  | No_reader
  | Listed of
      { rows : string list
      ; unread_sources : string list
      }
  | None_visible of { unread_sources : string list }
  | Found_by_search of { unread_sources : string list }
  | Settings_unread

(* The later copy of a Skill that is already published leaves the list whole.
   Any other rejection is a Skill the list does not show. *)
let hides_a_skill (rejection : Skill_catalog_snapshot.rejection) =
  match rejection.reason with
  | Exact_identity_duplicate _ -> false
  | Document_rejected _ | Document_unreadable _ | Invalid_package_id _ -> true
;;

(* A folder under the base path or the home is where Skills are looked for, and
   most workspaces and homes do not have each of them. An absolute path was
   chosen: an installed plugin, a Lane add-on or a folder an operator wrote
   down. That one going missing takes its Skills with it. *)
let absence_hides_skills (source : Skill_source_config.source) =
  match source.anchor with
  | Base_path | User_home -> false
  | Absolute -> true
;;

(* A source that was not read whole holds Skills this turn does not know about.
   Left unsaid, they read as Skills somebody deleted. *)
let unread_sources ~projection_diagnostics snapshot =
  let hidden =
    (Skill_catalog_snapshot.rejections snapshot
     |> List.filter hides_a_skill
     |> List.map (fun (rejection : Skill_catalog_snapshot.rejection) -> rejection.source_id))
    @ List.map
        (fun (diagnostic : Keeper_skill_catalog.projection_diagnostic) ->
           diagnostic.identity.source_id)
        projection_diagnostics
    |> List.map Skill_source_config.source_id_to_string
  in
  Skill_catalog_snapshot.sources snapshot
  |> List.filter_map (fun (scan : Skill_catalog_snapshot.source_scan) ->
       let id = Skill_source_config.source_id_to_string scan.source.source.id in
       match scan.observation with
       | Source_ready _ -> if List.exists (String.equal id) hidden then Some id else None
       | Source_missing _ | Source_unresolved (Anchor_unavailable _) ->
         if absence_hides_skills scan.source.source then Some id else None
       | Source_not_directory _
       | Source_unavailable _
       | Source_unresolved (Resolved _ | Anchor_invalid _ | Path_rejected _) -> Some id)
;;

(* A Keeper that names its Skills misses nothing while each of them is
   published, whatever else could not be read. *)
let may_miss_a_skill ~skill_names surface =
  match skill_names with
  | None -> true
  | Some (_ : string list) ->
    not
      (List.is_empty
         (Keeper_capability_surface.skill_projection surface).Keeper_skill_catalog.unavailable)
;;

let on_one_line text =
  String.split_on_char '\n' text
  |> List.map String.trim
  |> List.filter (fun line -> not (String.equal line ""))
  |> String.concat " "
;;

(* A description is text any Skill author wrote, and the block closes with a
   tag. *)
let row text = String_util.escape_xml_text (on_one_line text)

let name (skill : Keeper_instruction_skill.instruction_skill) = skill.reference.identity.name

let listed ~unread_sources render skills =
  (* The bytes decide whether a conversation is sent the list again, so the
     order a source was scanned in must not reach them. *)
  Listed
    { rows = List.sort String.compare (List.map (fun skill -> row (render skill)) skills)
    ; unread_sources
    }
;;

let of_turn ~snapshot ~projection_diagnostics ~skill_names ~withheld_sources ~surface =
  let open Result.Syntax in
  if not (Keeper_masc_tools.is_full (Keeper_capability_surface.masc_tools surface))
  then Ok No_reader
  else (
    let may_miss_a_skill = may_miss_a_skill ~skill_names surface in
    match Skill_catalog_snapshot.config_state snapshot with
    | Config_rejected _ | Config_unreadable _ ->
      Ok (if may_miss_a_skill then Settings_unread else None_visible { unread_sources = [] })
    | Configured _ ->
      let unread_sources =
        if may_miss_a_skill
        then
          List.filter
            (fun source -> not (List.exists (String.equal source) withheld_sources))
            (unread_sources ~projection_diagnostics snapshot)
        else []
      in
      let+ listing =
        Keeper_instruction_skill.listing
          ~available_list:(Keeper_capability_surface.skill_available_list surface)
          (Keeper_instruction_skill.instruction_skills_of_catalog
             (Keeper_capability_surface.skill_catalog surface))
      in
      match listing with
      | None -> None_visible { unread_sources }
      | Some (Skill_source_config.Deferred, _) -> Found_by_search { unread_sources }
      | Some (Names, skills) -> listed ~unread_sources name skills
      | Some (Names_and_descriptions, skills) ->
        listed
          ~unread_sources
          (fun (skill : Keeper_instruction_skill.instruction_skill) ->
             Printf.sprintf "%s: %s" (name skill) skill.description)
          skills)
;;

type carried =
  { text : string
  ; writers : Outside_text_writer.identity list
  }

let carried ~checkpoint_owner t =
  let from_host text = Some { text; writers = [] } in
  (* An Agent Core request with no list has nothing to take back, so the notice
     goes to it only for the sources it names. *)
  let only_for_unread unread_sources notice =
    match unread_sources with
    | [] -> None
    | _ :: _ -> from_host (notice ~unread_sources)
  in
  match t, checkpoint_owner with
  | No_reader, (Runtime_execution.Official_client | Masc_agent_core) -> None
  | Listed { rows; unread_sources }, (Runtime_execution.Official_client | Masc_agent_core) ->
    Some
      { text = Keeper_prompt.available_skills_block ~rows ~unread_sources
      ; writers = Outside_text_laws.entry_writers (Outside_text_laws.Carried_row None)
      }
  | Settings_unread, (Runtime_execution.Official_client | Masc_agent_core) ->
    from_host (Keeper_prompt.unread_skill_settings_block ())
  | None_visible { unread_sources }, Runtime_execution.Official_client ->
    from_host (Keeper_prompt.no_available_skills_block ~unread_sources)
  | None_visible { unread_sources }, Runtime_execution.Masc_agent_core ->
    only_for_unread unread_sources Keeper_prompt.no_available_skills_block
  | Found_by_search { unread_sources }, Runtime_execution.Official_client ->
    from_host (Keeper_prompt.available_skills_by_search_block ~unread_sources)
  | Found_by_search { unread_sources }, Runtime_execution.Masc_agent_core ->
    only_for_unread unread_sources Keeper_prompt.available_skills_by_search_block
;;
