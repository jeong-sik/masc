module Http = Http_server_eio
module Snapshot = Keeper_provider_input_snapshot
module Reply_capture = Server_keeper_reply_capture_read
module Formation = Keeper_memory_formation
module Event = Keeper_memory_os_events
module Message = Agent_core.Types
module World_store = World_memory_store

open Result.Syntax

type lookup =
  { turn_ref : Ids.Turn_ref.t
  ; index : int
  ; retrieval_id : string
  ; memory_id : string
  ; fact_version : string
  }

type world_origin = World_fact | World_recall
type world_evidence = History | Source of { event_seq : int }
type world_view = Capture | Evidence of { fact_id : string; evidence : world_evidence }

type request_lookup =
  | Tool_retrieval of lookup
  | Automatic_digest of { turn_ref : Ids.Turn_ref.t; index : int }
  | Captured_world of
      { turn_ref : Ids.Turn_ref.t
      ; index : int
      ; origin : world_origin
      ; view : world_view
      }

let parse_lookup req =
  let parameters = Uri.query (Uri.of_string req.Httpun.Request.target) in
  let values_for name =
    List.filter_map (fun (key, values) -> if String.equal key name then Some values else None)
      parameters
  in
  let exactly_one name =
    match values_for name with
    | [ [ value ] ] -> Ok value
    | [] | _ :: _ -> Error (name ^ " must occur exactly once with one value")
  in
  let parse name decode =
    let* raw = exactly_one name in
    match decode raw with
    | Some value -> Ok value
    | None -> Error ("invalid " ^ name)
  in
  let* reply_id =
    match values_for "reply_id" with
    | [] -> Ok None
    | [ [ id ] ] when id <> "" && String.equal (String.trim id) id -> Ok (Some id)
    | _ :: _ -> Error "reply_id must occur exactly once with one value"
  in
  let* turn_ref = parse "turn_ref" Ids.Turn_ref.of_string in
  let* index = parse "index" (fun value ->
    match int_of_string_opt value with
    | Some n when n >= 0 -> Some n
    | Some _ | None -> None) in
  let captured_world origin =
    let allowed = [ "origin"; "turn_ref"; "index"; "reply_id"; "expected_base_path"; "expected_masc_root" ] in
    let parse_world_view view allowed =
      if List.for_all (fun (name, _) -> List.mem name allowed) parameters
      then Ok (Captured_world { turn_ref; index; origin; view })
      else Error "unexpected World memory evidence coordinates"
    in
    let parse_evidence evidence allowed =
      let* fact_id = parse "fact_id" (fun value ->
        if World_memory_types.is_world_fact_id value then Some value else None) in
      parse_world_view (Evidence { fact_id; evidence }) ("view" :: "fact_id" :: allowed)
    in
    match values_for "view" with
    | [] -> parse_world_view Capture allowed
    | [ [ "history" ] ] -> parse_evidence History allowed
    | [ [ "source" ] ] ->
      let* event_seq = parse "event_seq" (fun value ->
        match int_of_string_opt value with
        | Some seq when seq > 0 -> Some seq
        | Some _ | None -> None) in
      parse_evidence (Source { event_seq }) ("event_seq" :: allowed)
    | _ :: _ -> Error "invalid World memory evidence view"
  in
  let* lookup =
    match values_for "origin" with
    | [] ->
      let* retrieval_id = parse "retrieval_id" (fun value ->
        Result.to_option (Random_id.parse_uuid_v7 value)) in
      let ordinary_id value =
        if Keeper_memory_os_types.is_ordinary_memory_id value then Some value else None
      in
      let* memory_id = parse "memory_id" ordinary_id in
      let* fact_version = parse "fact_version" ordinary_id in
      Ok (Tool_retrieval { turn_ref; index; retrieval_id; memory_id; fact_version })
    | [ [ "automatic_digest" ] ] ->
      let supplied_coordinates =
        [ "retrieval_id"; "memory_id"; "fact_version"; "snapshot_sha256"; "snapshot_revision" ]
      in
      if List.exists (fun name -> List.mem_assoc name parameters) supplied_coordinates
      then Error "automatic digest accepts only captured turn and part coordinates"
      else Ok (Automatic_digest { turn_ref; index })
    | [ [ "world_fact" ] ] -> captured_world World_fact
    | [ [ "world_recall" ] ] -> captured_world World_recall
    | [ [ _ ] ] -> Error "invalid origin"
    | _ -> Error "origin must occur exactly once with one value"
  in
  Ok (reply_id, lookup)
;;

type read_error =
  | Not_found
  | Unavailable

let snapshot_error = function
  | Snapshot.Snapshot_not_found _ | Snapshot.Part_not_found _ -> Not_found
  | Snapshot.Unknown_keeper _ | Snapshot.Store_read_failed _ | Snapshot.Malformed_snapshot _
  | Snapshot.Artifact_unreadable _ -> Unavailable
;;

(* A projected tool exchange starts with one assistant message followed by
   its contiguous tool results. Find the owner of the selected result from
   the manifest, so only these two captured artifacts need to be opened. *)
let assistant_index_for_result index (manifest : Snapshot.manifest) =
  let rec walk assistant_index = function
    | [] -> None
    | (part : Snapshot.part) :: rest ->
      let role =
        match part.part_kind with
        | Snapshot.Message { role; origin = _ } -> Some role
        | Snapshot.System_prompt | Snapshot.Tool_schema _ -> None
      in
      if part.part_index = index
      then (
        match role with
        | Some Message.Tool -> assistant_index
        | Some (Message.Assistant | Message.System | Message.User) | None -> None)
      else
        match role with
        | Some Message.Tool -> walk assistant_index rest
        | Some Message.Assistant -> walk (Some part.part_index) rest
        | Some (Message.System | Message.User) | None -> walk None rest
  in
  walk None manifest.mf_parts
;;

let single_field name fields =
  match List.filter_map (fun (key, value) -> if String.equal name key then Some value else None)
          fields with
  | [ value ] -> Some value
  | [] | _ :: _ -> None
;;

let matches_payload lookup (json : Yojson.Safe.t) =
  let matches_fact = function
    | `Assoc fields ->
      single_field "store" fields = Some (`String "current_memory_snapshot")
      && single_field "memory_id" fields = Some (`String lookup.memory_id)
      && single_field "fact_version" fields = Some (`String lookup.fact_version)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  match json with
  | `Assoc fields ->
    single_field "retrieval_id" fields = Some (`String lookup.retrieval_id)
    && (match single_field "matches" fields with
        | Some (`List matches) ->
          (match List.filter matches_fact matches with
           | [ _ ] -> true
           | [] | _ :: _ -> false)
        | Some _ | None -> false)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

let rec unique_json_fields (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.length (List.sort_uniq String.compare (List.map fst fields)) = List.length fields
    && List.for_all (fun (_, value) -> unique_json_fields value) fields
  | `List values -> List.for_all unique_json_fields values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> true
;;

let decode_captured_message ~reject_duplicate_fields text =
  match
    let json = Yojson.Safe.from_string text in
    if reject_duplicate_fields && not (unique_json_fields json) then Error Unavailable
    else Ok (Keeper_context_core_message_json.message_of_json json)
  with
  | outcome -> outcome
  | exception (Yojson.Json_error _ | Invalid_argument _) -> Error Unavailable
;;

let read_captured_message ?(reject_duplicate_fields = false) ~config ~keeper ~turn_ref ~index manifest =
  let* part =
    Snapshot.read_manifest_part ~config ~keeper ~turn_ref ~index manifest
    |> Result.map_error snapshot_error
  in
  decode_captured_message ~reject_duplicate_fields part.pc_text
;;

let captured_search_id lookup (message : Message.message) =
  if message.role <> Message.Tool then None
  else
    let search_refs =
      List.filter_map (function
        | Message.ToolResult
            { tool_use_id; content; outcome; json; content_blocks }
          when Option.is_none content_blocks
               && not (Message.tool_result_outcome_is_error outcome)
               && (match Yojson.Safe.from_string content with
                | payload ->
                  matches_payload lookup payload
                  && Option.fold ~none:true ~some:(matches_payload lookup) json
                | exception Yojson.Json_error _ -> false) -> Some tool_use_id
        | Message.ToolResult _
        | Message.Text _ | Message.Thinking _ | Message.ReasoningDetails _
        | Message.RedactedThinking _ | Message.ToolUse _ | Message.ToolReference _
        | Message.Image _ | Message.Document _ | Message.Audio _ -> None)
        message.content
    in
    match search_refs with
    | [ tool_use_id ] -> Some tool_use_id
    | [] | _ :: _ -> None
;;

let captured_tool_input ~descriptor_id tool_use_id (message : Message.message) =
  if message.role <> Message.Assistant then None
  else
    let calls =
      List.filter_map (function
        | Message.ToolUse { id; name; input } when String.equal id tool_use_id ->
          Some (name, input)
        | Message.ToolUse _ | Message.ToolResult _
        | Message.Text _ | Message.Thinking _ | Message.ReasoningDetails _
        | Message.RedactedThinking _ | Message.ToolReference _
        | Message.Image _ | Message.Document _ | Message.Audio _ -> None)
        message.content
    in
    match calls, Keeper_tool_descriptor.find_id descriptor_id with
    | [ name, input ], Some descriptor ->
      if List.exists (String.equal name) (Keeper_tool_descriptor.keeper_model_names descriptor)
      then Some input
      else None
    | _, _ -> None
;;

let captured_search_tool_use_id ~config (manifest : Snapshot.manifest) (part : Snapshot.part_content) =
  let open Option.Syntax in
  let* _ = manifest.mf_snapshot.reply_request_node_id in
  let* assistant_index = assistant_index_for_result part.pc_part.part_index manifest in
  let* result = decode_captured_message ~reject_duplicate_fields:true part.pc_text |> Result.to_option in
  if result.role <> Message.Tool then None
  else
    let* tool_use_id =
      match result.tool_call_id, result.content with
      | Some owner, [ Message.ToolResult { tool_use_id; outcome; content_blocks; _ } ]
        when Option.is_none content_blocks && String.trim tool_use_id <> ""
             && String.equal owner tool_use_id
             && not (Message.tool_result_outcome_is_error outcome) -> Some tool_use_id
      | Some _, [ (Message.ToolResult _ | Message.Text _ | Message.Thinking _
                  | Message.ReasoningDetails _ | Message.RedactedThinking _ | Message.ToolUse _
                  | Message.ToolReference _ | Message.Image _ | Message.Document _ | Message.Audio _) ]
      | Some _, ([] | _ :: _ :: _) | None, _ -> None
    in
    let* assistant =
      read_captured_message ~reject_duplicate_fields:true ~config ~keeper:part.pc_keeper
        ~turn_ref:part.pc_turn_ref ~index:assistant_index manifest
      |> Result.to_option
    in
    let+ _ = captured_tool_input ~descriptor_id:"keeper.memory.search" tool_use_id assistant in
    tool_use_id
;;

let verify_capture ~config ~keeper ~(manifest : Snapshot.manifest) lookup =
  let turn_ref = lookup.turn_ref in
  match manifest.mf_snapshot.reply_request_node_id, assistant_index_for_result lookup.index manifest with
  | Some _, Some assistant_index ->
    let* result = read_captured_message ~config ~keeper ~turn_ref ~index:lookup.index manifest in
    (match captured_search_id lookup result with
     | None -> Error Not_found
     | Some tool_use_id ->
       let* assistant = read_captured_message ~config ~keeper ~turn_ref ~index:assistant_index manifest in
       if Option.is_some (captured_tool_input ~descriptor_id:"keeper.memory.search" tool_use_id assistant)
       then Ok ()
       else Error Not_found)
  | None, _ | Some _, None -> Error Not_found
;;

let world_fact_of_payload (json : Yojson.Safe.t) : World_store.captured_fact_version option =
  let open Option.Syntax in
  let fields = function
    | `Assoc fields -> Some fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  in
  let* payload = fields json in
  let* memory = Option.bind (single_field "workspace_memory" payload) fields in
  if single_field "ok" payload <> Some (`Bool true)
     || single_field "backend" payload <> Some (`String "sqlite_wal_mvcc")
     || single_field "found" memory <> Some (`Bool true)
  then None
  else
    let* fact = Option.bind (single_field "fact" memory) fields in
    match single_field "fact_id" fact, single_field "claim" fact,
          single_field "revision" fact, single_field "updated_seq" fact,
          single_field "scope" fact, single_field "lifecycle" fact,
          single_field "edges" memory with
    | Some (`String fact_id), Some (`String claim), Some (`Int revision),
      Some (`Int updated_seq), Some (`String scope), Some (`String lifecycle), Some (`List _)
      when World_memory_types.is_world_fact_id fact_id
           && (match World_memory_types.scope_of_string scope with
               | Ok (World_memory_types.Shared _) -> true
               | Ok (World_memory_types.Private _) | Error _ -> false)
           && Option.exists World_memory_types.is_active_lifecycle
                (World_memory_types.lifecycle_of_string lifecycle)
           && revision > 0 && updated_seq > 0 ->
      Some { World_store.fact_id; claim; revision; updated_seq }
    | _, _, _, _, _, _, _ -> None
;;

let captured_world_fact (message : Message.message) =
  if message.role <> Message.Tool then None
  else
    match message.content with
    | [ Message.ToolResult { tool_use_id; content; outcome; json; content_blocks } ] ->
      if tool_use_id = "" || message.tool_call_id <> Some tool_use_id
         || Option.is_some content_blocks || Message.tool_result_outcome_is_error outcome
      then None
      else
        (match Yojson.Safe.from_string content with
         | payload ->
           if unique_json_fields payload && Option.fold ~none:true ~some:(Yojson.Safe.equal payload) json
           then Option.map (fun fact -> tool_use_id, fact) (world_fact_of_payload payload)
           else None
         | exception Yojson.Json_error _ -> None)
    | [] | _ :: _ :: _
    | [ (Message.Text _ | Message.Thinking _ | Message.ReasoningDetails _
        | Message.RedactedThinking _ | Message.ToolUse _ | Message.ToolReference _
        | Message.Image _ | Message.Document _ | Message.Audio _) ] -> None
;;

let read_world_fact ~config ~keeper ~turn_ref ~index ~(manifest : Snapshot.manifest) =
  match manifest.mf_snapshot.reply_request_node_id, assistant_index_for_result index manifest with
  | Some _, Some assistant_index ->
    let read_message ~index =
      read_captured_message ~reject_duplicate_fields:true ~config ~keeper ~turn_ref ~index manifest
    in
    let* result = read_message ~index in
    (match captured_world_fact result with
     | None -> Error Not_found
     | Some (tool_use_id, fact) ->
       let* assistant = read_message ~index:assistant_index in
       let input = captured_tool_input ~descriptor_id:"keeper.workspace.memory.read" tool_use_id assistant in
       if input <> Some (`Assoc [ "id", `String fact.fact_id ]) then Error Not_found
       else Ok fact)
  | None, _ | Some _, None -> Error Not_found
;;

module Proof = Keeper_memory_formation_proof

let formation_event_json event = Proof.event_to_json (Formation.proof_event event)
let formation_status formation = Proof.coverage_to_string (Formation.proof_coverage formation)

let response_json lookup ~status events =
  `Assoc
    [ "schema", `String "masc.reply-memory-formation.v1"
    ; "retrieval_id", `String lookup.retrieval_id
    ; "memory_id", `String lookup.memory_id
    ; "fact_version", `String lookup.fact_version
    ; "status", `String status
    ; "events", `List events
    ]
;;

let read_retrieval ~(config : Workspace.config) ~keeper ~manifest lookup =
  let* () = verify_capture ~config ~keeper ~manifest lookup in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  let* event =
    Event.find_observed_version ~keepers_dir ~keeper_id:keeper
      ~retrieval_id:lookup.retrieval_id ~memory_id:lookup.memory_id
    |> Result.map_error (fun _ -> Unavailable)
  in
  match event with
  | None -> Error Not_found
  | Some { observed_version = None; _ } -> Error Unavailable
  | Some { observed_version = Some observed; _ }
    when not (String.equal lookup.fact_version observed.fact_version) -> Error Unavailable
  | Some { observed_version = Some { snapshot_sha256 = None; _ }; _ } ->
    Ok (response_json lookup ~status:"unavailable" [])
  | Some { observed_version = Some { snapshot_sha256 = Some snapshot_sha256; snapshot_revision; _ }; _ } ->
    let turns_dir = Workspace.keepers_runtime_dir config in
    (match Formation.resolve ~keepers_dir ~turns_dir ~keeper_id:keeper
             ~memory_id:lookup.memory_id ~fact_version:lookup.fact_version
             ~snapshot_sha256 ~snapshot_revision with
     | Ok formation ->
       Ok (response_json lookup ~status:(formation_status formation)
             (List.map formation_event_json formation.events))
     | Error (Formation.Snapshot_not_retained | Formation.Fact_version_unproved) ->
       Ok (response_json lookup ~status:"unavailable" [])
     | Error (Formation.Snapshot_ambiguous | Formation.Journal_unreadable) -> Error Unavailable)
;;

let verify_automatic_capture ~config ~keeper ~turn_ref ~index ~(manifest : Snapshot.manifest) =
  let snapshot = manifest.mf_snapshot in
  match snapshot.reply_request_node_id, snapshot.automatic_memory_digest with
  | Some _, Some digest ->
    let message_offset = if Option.is_some snapshot.system_prompt then 1 else 0 in
    if index <> message_offset + digest.captured_message_index then Error Not_found
    else
      let* message = read_captured_message ~config ~keeper ~turn_ref ~index manifest in
      (match message.role, message.origin, message.content with
       | User, Outside_context, [ Text _ ] ->
         if message.name = None && message.tool_call_id = None && message.metadata = []
         then Ok digest
         else Error Not_found
       | (Assistant | System | Tool), _, _
       | User, (Conversation | System_context | Historical_system_context
               | Recovery_instruction | Tool_result_followup | Agent_instruction), _
       | User, Outside_context, ([] | _ :: _ :: _)
       | User, Outside_context,
         [ (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _
           | ToolReference _ | Image _ | Document _ | Audio _) ] -> Error Not_found)
  | None, _ | Some _, None -> Error Not_found
;;

let source_fact_json ?source_turn_refs (memory_id, fact_version) ~claim ~status ~events =
  let fields =
    [ "memory_id", `String memory_id
    ; "fact_version", `String fact_version
    ; "claim", (match claim with Some text -> `String text | None -> `Null)
    ; "status", `String status
    ; "events", `List events
    ]
  in
  match source_turn_refs with
  | None -> `Assoc fields
  | Some refs -> `Assoc (fields @ [ "source_turn_refs", `List (List.map Ids.Turn_ref.to_yojson refs) ])
;;

let automatic_fact_json ?source_turn_refs identity (claim, formation) =
  let status, events =
    match formation with
    | Ok formation -> formation_status formation, List.map formation_event_json formation.events
    | Error _ -> "unavailable", []
  in
  source_fact_json ?source_turn_refs identity ~claim ~status ~events
;;

let read_automatic ~(config : Workspace.config) ~keeper ~turn_ref ~index ~manifest =
  let* digest = verify_automatic_capture ~config ~keeper ~turn_ref ~index ~manifest in
  let facts =
    List.map (fun (fact : Keeper_memory_os_recall.ordinary_fact) ->
      fact.memory_id, fact.fact_version) digest.facts
  in
  let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
  let turns_dir = Workspace.keepers_runtime_dir config in
  let resolved =
    Formation.resolve_many ~keepers_dir ~turns_dir ~keeper_id:keeper ~facts
      ~snapshot_sha256:digest.snapshot_sha256 ~snapshot_revision:digest.snapshot_revision
  in
  if List.length facts <> List.length resolved then Error Unavailable
  else
    Ok (`Assoc
      [ "schema", `String "masc.reply-automatic-memory-formation.v1"
      ; "turn_ref", Ids.Turn_ref.to_yojson turn_ref
      ; "part_index", `Int index
      ; "snapshot_revision", `Int digest.snapshot_revision
      ; "facts", `List (List.map2 automatic_fact_json facts resolved)
      ])
;;

let read_world_recall ~config ~keeper ~turn_ref ~index ~(manifest : Snapshot.manifest) =
  let snapshot = manifest.mf_snapshot in
  match snapshot.reply_request_node_id, snapshot.automatic_world_recall with
  | Some _, Some recall ->
    let message_offset = if Option.is_some snapshot.system_prompt then 1 else 0 in
    if index <> message_offset + recall.world_message_index then Error Not_found
    else
      let* message = read_captured_message ~config ~keeper ~turn_ref ~index manifest in
      if message.role <> Message.User || message.origin <> Message.System_context
         || message.name <> None || message.tool_call_id <> None || message.metadata <> []
      then Error Not_found
      else
        (match message.content with
         | [ Text _ ] -> Ok recall.world_facts
         | [] | _ :: _ :: _
         | [ (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _
             | ToolReference _ | Image _ | Document _ | Audio _) ] -> Error Not_found)
  | None, _ | Some _, None -> Error Not_found
;;

let world_capture_json ~schema ~turn_ref ~index payload =
  `Assoc
    ([ "schema", `String schema
     ; "turn_ref", Ids.Turn_ref.to_yojson turn_ref
     ; "index", `Int index
     ] @ payload)
;;

let world_history_event_json ~can_read_source ~captured_claim (event : World_store.fact_history_event) =
  let action =
    match event.action with
    | Recorded -> "recorded"
    | Revised -> "revised"
    | Retracted -> "retracted"
  in
  let keeper_id, source_available =
    match event.writer with
    | Some (Librarian_promotion { keeper_id }) ->
      `String keeper_id, event.promotion_source_recorded && can_read_source keeper_id
    | None -> `Null, false
  in
  `Assoc
    [ "seq", `Int event.seq
    ; "revision", `Int event.revision
    ; "at_unix", `Float event.at_unix
    ; "lifecycle", `String (World_memory_types.lifecycle_to_string event.lifecycle)
    ; "action", `String action
    ; "actor", `String event.actor
    ; "keeper_id", keeper_id
    ; "source_available", `Bool source_available
    ; "claim", (if String.equal event.claim captured_claim then `Null else `String event.claim)
    ]
;;

let read_world_history ~config ~turn_ref ~index ~can_read_source (fact : World_store.captured_fact_version) =
  let base_path = config.Workspace.base_path in
  let* histories =
    World_store.read_fact_histories_for_reply ~base_path [ fact ]
    |> Result.map_error (fun _ -> Unavailable)
  in
  (* The captured words stand in this Keeper's own record. Other words can be
     those of a Keeper that proposed the fact later, so a version with other
     words goes to a reader of every Keeper the fact came from. *)
  let* readable =
    World_store.read_fact_with_edges ~include_inactive:true
      ~reads_fact:(World_memory_types.fact_readable ~reads_keeper:can_read_source)
      ~base_path ~fact_id:fact.fact_id ()
    |> Result.map_error (fun _ -> Unavailable)
  in
  let shown (event : World_store.fact_history_event) =
    Option.is_some readable || String.equal event.claim fact.claim
  in
  let* status, events =
    match histories with
    | [ Some history ] ->
      let events = List.filter shown history.events in
      let whole = history.complete && List.compare_lengths events history.events = 0 in
      Ok ((if whole then "complete" else "partial"), events)
    | [ None ] -> Ok ("unavailable", [])
    | [] | _ :: _ :: _ -> Error Unavailable
  in
  Ok (world_capture_json ~schema:"masc.reply-world-fact-history.v1" ~turn_ref ~index
    [ "fact_id", `String fact.fact_id
    ; "revision", `Int fact.revision
    ; "updated_seq", `Int fact.updated_seq
    ; "status", `String status
    ; "events", `List (List.map (world_history_event_json ~can_read_source ~captured_claim:fact.claim) events)
    ])
;;

let read_world_source ~(config : Workspace.config) ~turn_ref ~index ~can_read_source
      (fact : World_store.captured_fact_version) ~event_seq =
  let* source =
    World_store.read_promotion_source_for_reply ~base_path:config.base_path fact
      ~event_seq ~can_read_source
    |> Result.map_error (fun _ -> Unavailable) in
  match source with
  | None -> Error Not_found
  | Some (keeper, receipt) ->
    let facts = List.filter_map
        (fun (source : Librarian_lifecycle.world_promotion_source) ->
           match source.formation with
           | Some _ -> None
           | None -> Some (source.memory_id, source.fact_version))
        receipt.sources in
    let keepers_dir = (Keeper_memory_writers.binding ~base_path:config.base_path).keepers_dir in
    let turns_dir = Workspace.keepers_runtime_dir config in
    let resolved =
      Formation.resolve_many ~keepers_dir ~turns_dir ~keeper_id:keeper ~facts
        ~snapshot_sha256:receipt.snapshot_sha256 ~snapshot_revision:receipt.snapshot_revision
    in
    if List.length facts <> List.length resolved then Error Unavailable
    else
      let by_fact = List.combine facts resolved in
      let source_json (source : Librarian_lifecycle.world_promotion_source) =
        let identity = source.memory_id, source.fact_version in
        let source_turn_refs = source.turn_refs in
        match source.formation with
        | Some proof ->
          source_fact_json ~source_turn_refs identity ~claim:(Some proof.claim)
            ~status:(Proof.coverage_to_string proof.coverage)
            ~events:(List.map Proof.event_to_json proof.events)
        | None ->
          let result = Option.value (List.assoc_opt identity by_fact)
              ~default:(None, Error Formation.Fact_version_unproved) in
          automatic_fact_json ~source_turn_refs identity result
      in
      Ok (world_capture_json ~schema:"masc.reply-world-promotion-source.v1" ~turn_ref ~index
        [ "fact_id", `String fact.fact_id
        ; "revision", `Int fact.revision
        ; "updated_seq", `Int fact.updated_seq
        ; "event_seq", `Int event_seq
        ; "keeper_id", `String keeper
        ; "facts", `List (List.map source_json receipt.sources)
        ])
;;

let read_captured_world ~config ~keeper ~turn_ref ~index ~manifest ~can_read_source ~origin ~view =
  let read_evidence fact = function
    | History -> read_world_history ~config ~turn_ref ~index ~can_read_source fact
    | Source { event_seq } ->
      read_world_source ~config ~turn_ref ~index ~can_read_source fact ~event_seq
  in
  match origin, view with
  | World_fact, Capture ->
    let* fact = read_world_fact ~config ~keeper ~turn_ref ~index ~manifest in
    Ok (world_capture_json ~schema:"masc.reply-world-fact.v1" ~turn_ref ~index
      [ "fact", `Assoc
          [ "fact_id", `String fact.fact_id
          ; "claim", `String fact.claim
          ; "revision", `Int fact.revision
          ; "updated_seq", `Int fact.updated_seq
          ]
      ])
  | World_recall, Capture ->
    let* facts = read_world_recall ~config ~keeper ~turn_ref ~index ~manifest in
    Ok (world_capture_json ~schema:"masc.reply-automatic-world-recall.v1" ~turn_ref ~index
      [ "facts", `List (List.map (Snapshot.world_recall_fact_to_json ~include_details:true) facts) ])
  | World_fact, Evidence { fact_id; evidence } ->
    let* fact = read_world_fact ~config ~keeper ~turn_ref ~index ~manifest in
    if not (String.equal fact_id fact.fact_id) then Error Not_found
    else read_evidence fact evidence
  | World_recall, Evidence { fact_id; evidence } ->
    let* facts = read_world_recall ~config ~keeper ~turn_ref ~index ~manifest in
    match List.find_opt (fun (fact : Keeper_workspace_memory_host_recall.delivered_fact) ->
      String.equal fact_id fact.fact_id) facts with
    | None -> Error Not_found
    | Some { fact_id; claim; revision; updated_seq; selection_use = _ } ->
      read_evidence { fact_id; claim; revision; updated_seq } evidence
;;

let read_manifest ~config ~keeper ~turn_ref = function
  | None -> Snapshot.read_manifest ~config ~keeper ~turn_ref |> Result.map_error snapshot_error
  | Some reply_id ->
    (match Reply_capture.resolve ~config ~keeper ~reply_id ~expected_turn:(Some turn_ref) with
     | Ok (Reply_capture.Captured { manifest; _ }) -> Ok manifest
     | Ok (Legacy _ | Unobserved _ | Storage_failed _ | Capture_unavailable _)
     | Error Reply_capture.Not_found -> Error Not_found
     | Error Reply_capture.Unavailable -> Error Unavailable)
;;

let read ~config ~keeper ~can_read_source ~reply_id lookup =
  let turn_ref =
    match lookup with
    | Tool_retrieval { turn_ref; _ } | Automatic_digest { turn_ref; _ }
    | Captured_world { turn_ref; _ } -> turn_ref
  in
  let* manifest = read_manifest ~config ~keeper ~turn_ref reply_id in
  let* json =
    match lookup with
    | Tool_retrieval lookup -> read_retrieval ~config ~keeper ~manifest lookup
    | Automatic_digest { turn_ref; index } -> read_automatic ~config ~keeper ~turn_ref ~index ~manifest
    | Captured_world { turn_ref; index; origin; view } ->
      read_captured_world ~config ~keeper ~turn_ref ~index ~manifest ~can_read_source ~origin ~view
  in
  match reply_id, json with
  | None, json -> Ok json
  | Some id, `Assoc fields -> Ok (`Assoc (("reply_id", `String id) :: fields))
  | Some _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) -> Error Unavailable
;;

let handle_get state req reqd keeper =
  let respond ~status json =
    Http.Response.bytes ~status
      ~headers:[ "cache-control", "no-store"; "referrer-policy", "no-referrer" ]
      ~content_type:"application/json; charset=utf-8"
      (Yojson.Safe.to_string json) reqd
  in
  let error ~status detail = respond ~status (`Assoc [ "error", `String detail ]) in
  if not (Keeper_config.validate_name keeper) then
    error ~status:`Bad_request "invalid keeper name"
  else
    match parse_lookup req with
    | Error detail -> error ~status:`Bad_request detail
    | Ok (reply_id, lookup) ->
      let config = Mcp_server.workspace_config state in
      let can_read_source =
        match Server_auth_context.current () with
        | None -> fun _ -> false
        | Some { caller; state } ->
          fun keeper -> Server_auth_context.can_read_keeper_private ~state caller ~keeper
      in
      match
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          read ~config ~keeper ~can_read_source ~reply_id lookup)
      with
      | Ok json -> respond ~status:`OK json
      | Error Not_found -> error ~status:`Not_found "reply memory receipt not found"
      | Error Unavailable -> error ~status:`Service_unavailable "reply memory evidence unavailable"
;;
