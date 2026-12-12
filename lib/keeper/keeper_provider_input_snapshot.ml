(* Field names carry a per-record prefix. Four records here shared [bytes],
   four shared [index], and two shared [artifact]; OCaml gives an unqualified
   field to the last record that declared it, so every unannotated access was
   resolving against whichever record happened to be defined last. That cost
   twelve build repairs in one merge burst (#32298) and two more after it. *)
type artifact =
  { art_bytes : int
  ; art_content_ref : string
  }

type message =
  { msg_index : int
  ; msg_role : Agent_core.Types.role
  ; msg_origin : Agent_core.Types.message_origin option
  ; msg_artifact : artifact
  ; msg_media : (string * Agent_core.History.stored) list
  }

type tool_schema =
  { ts_index : int
  ; ts_name : string
  ; ts_artifact : artifact
  }

type pending_ordinary_digest =
  { bound_message_index : int
  ; source : Keeper_memory_os_recall.ordinary_digest_proof
  }

let bind_ordinary_digest ?fleet_context ~outside_text source messages =
  let matches (message : Agent_core.Types.message) =
    match fleet_context with
    | Some projection -> Keeper_fleet_context.matches_outside projection ~issued:outside_text message
    | None ->
      message.role = User && message.name = None && message.tool_call_id = None
      && message.metadata = [] && message.content = [ Text outside_text ]
  in
  let rec find_unique index found = function
    | [] -> found
    | (message : Agent_core.Types.message) :: rest ->
      let next = index + 1 in
      (match message.origin with
      | Outside_context when matches message ->
        (match found with
        | None -> find_unique next (Some { bound_message_index = index; source }) rest
        | Some _ -> None)
      | Outside_context | System_context | Recovery_instruction ->
        find_unique next found rest
      | Conversation | Historical_system_context | Tool_result_followup | Agent_instruction ->
        find_unique next None rest)
  in
  find_unique 0 None messages
;;

type ordinary_digest =
  { captured_message_index : int
  ; snapshot_revision : int
  ; snapshot_sha256 : Agent_core.Checkpoint_objects.digest
  ; facts : Keeper_memory_os_recall.ordinary_fact list
  }

type automatic_world_recall =
  { world_message_index : int
  ; world_facts : Keeper_workspace_memory_host_recall.delivered_fact list
  }

type pending_world_recall = automatic_world_recall

let bind_world_recall ~system_text world_facts messages =
  let expected = Agent_core.Agent_turn.make_system_context_message system_text in
  let rec find index found = function
    | [] -> found
    | (message : Agent_core.Types.message) :: rest ->
      let next = index + 1 in
      (match message.origin with
       | System_context when message = expected ->
         (match found with None -> find next (Some index) rest | Some _ -> None)
       | Outside_context | System_context | Recovery_instruction -> find next found rest
       | Conversation | Historical_system_context | Tool_result_followup | Agent_instruction ->
         find next None rest)
  in
  match world_facts with
  | [] -> None
  | _ :: _ when not (String.is_valid_utf_8 system_text)
                || List.exists (fun (fact : Keeper_workspace_memory_host_recall.delivered_fact) ->
                     not (String.is_valid_utf_8 fact.claim)) world_facts -> None
  | _ :: _ ->
    Option.bind (find 0 None messages) (fun world_message_index ->
      (* The snapshot keeps the last canonical projection, before native
         lowering. A trailing Recovery_instruction is another native user
         span in turn-scoped mode and spends an earlier System context. *)
      let module Lowering = Llm_provider.Message_origin_lowering in
      let placed = Lowering.drop_expired_turn_scoped_contexts Lowering.Turn_scoped_system_context messages in
      if List.mem world_message_index placed.source_indices
      then Some { world_message_index; world_facts }
      else None)
;;

type t =
  { keeper : string
  ; trace_id : string
  ; absolute_turn : int
  ; turn_ref : Ids.Turn_ref.t
  ; runtime_profile : string
  ; captured_at : float
  ; wire : Llm_provider.Request_wire_observer.observation
  ; reply_request_node_id : string option
  ; reply_capture_id : Keeper_reply_capture.id option
  ; automatic_memory_digest : ordinary_digest option
  ; automatic_world_recall : automatic_world_recall option
  ; system_prompt : artifact option
  ; messages : message list
  ; tool_schemas : tool_schema list
  }

(* One retained part of a request, in the order the request carries them:
   the system prompt, the messages, the tool schemas. [part_index] is the
   position in that order, so a part request names one part of one row. *)
type part_kind =
  | System_prompt
  | Message of
      { role : Agent_core.Types.role
      ; origin : Agent_core.Types.message_origin option
      }
  | Tool_schema of { name : string }

type part =
  { part_index : int
  ; part_kind : part_kind
  ; part_bytes : int
  ; part_sha256 : string
  }

type manifest =
  { mf_snapshot : t
  ; mf_parts : part list
  }

type part_content =
  { pc_keeper : string
  ; pc_turn_ref : Ids.Turn_ref.t
  ; pc_part : part
  ; pc_text : string
  }

type read_error =
  | Unknown_keeper of string
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed_snapshot of string
  | Snapshot_not_found of Ids.Turn_ref.t
  | Invalid_artifact_reference of string
  | Artifact_read_failed of string
  | Artifact_missing of string
  | Artifact_length_mismatch of
      { sha256 : string
      ; expected : int
      ; actual : int
      }
  | Part_not_found of
      { turn_ref : Ids.Turn_ref.t
      ; index : int
      }

open Result.Syntax

module Artifact_key = struct
  type t = string * string

  let compare (left_sha, left_mime) (right_sha, right_mime) =
    match String.compare left_sha right_sha with
    | 0 -> String.compare left_mime right_mime
    | order -> order
  ;;
end

module Artifact_map = Map.Make (Artifact_key)

let read_error_to_string = function
  | Unknown_keeper keeper -> Printf.sprintf "invalid keeper name: %s" keeper
  | Store_read_failed error -> Dated_jsonl.read_error_to_string error
  | Malformed_snapshot detail -> "provider-input snapshot is malformed: " ^ detail
  | Snapshot_not_found turn_ref ->
    Printf.sprintf
      "no provider-input snapshot for %s"
      (Ids.Turn_ref.to_string turn_ref)
  | Invalid_artifact_reference detail ->
    "provider-input artifact reference is invalid: " ^ detail
  | Artifact_read_failed detail -> "provider-input artifact read failed: " ^ detail
  | Artifact_missing sha256 -> "provider-input artifact is absent: " ^ sha256
  | Artifact_length_mismatch { sha256; expected; actual } ->
    Printf.sprintf
      "provider-input artifact length mismatch sha256=%s expected=%d actual=%d"
      sha256
      expected
      actual
  | Part_not_found { turn_ref; index } ->
    Printf.sprintf
      "provider-input for %s has no part %d"
      (Ids.Turn_ref.to_string turn_ref)
      index
;;

(* The JSON keys keep their old spelling: the prefixes name fields in OCaml,
   not the persisted schema, and renaming those would strand every row already
   on disk. *)
let artifact_to_json artifact =
  `Assoc
    [ "bytes", `Int artifact.art_bytes
    ; "content_ref", `String artifact.art_content_ref
    ]
;;

let message_origin_fields = function
  | None -> []
  | Some origin -> [ "origin", `String (Agent_core.Types.message_origin_to_string origin) ]
;;

let message_to_json message =
  let media =
    List.map
      (fun (media_type, stored) -> Agent_core.History.stored_source_to_json ~media_type stored)
      message.msg_media
  in
  `Assoc
    ([ "index", `Int message.msg_index
     ; "role", `String (Agent_core.Types.role_to_string message.msg_role)
     ; "artifact", artifact_to_json message.msg_artifact
     ; "media", `List media
     ]
     @ message_origin_fields message.msg_origin)
;;

let tool_schema_to_json tool =
  `Assoc
    [ "index", `Int tool.ts_index
    ; "name", `String tool.ts_name
    ; "artifact", artifact_to_json tool.ts_artifact
    ]
;;

let ordinary_digest_summary (digest : ordinary_digest) =
  let fact (source : Keeper_memory_os_recall.ordinary_fact) =
    `Assoc [ "memory_id", `String source.memory_id; "fact_version", `String source.fact_version ]
  in
  [ "snapshot_revision", `Int digest.snapshot_revision
  ; "facts", `List (List.map fact digest.facts)
  ]
;;

let ordinary_digest_to_json digest =
  `Assoc
    ([ "message_index", `Int digest.captured_message_index
     ; "snapshot_sha256", `String (digest.snapshot_sha256 :> string)
     ]
     @ ordinary_digest_summary digest)
;;

let world_recall_fact_to_json ~include_details
      (fact : Keeper_workspace_memory_host_recall.delivered_fact) =
  let details =
    if include_details then
      ("claim", `String fact.claim)
      :: (match fact.selection_use with
          | None -> []
          | Some use ->
            [ "selection_use", `String (Keeper_workspace_memory_selection.use_to_string use) ])
    else []
  in
  `Assoc
    ([ "fact_id", `String fact.fact_id
     ; "revision", `Int fact.revision
     ; "updated_seq", `Int fact.updated_seq
     ] @ details)
;;

let world_recall_to_json ~index_key ~index ~include_details recall =
  `Assoc
    [ index_key, `Int index
    ; "facts", `List (List.map (world_recall_fact_to_json ~include_details) recall.world_facts)
    ]
;;

let message_rows_match_archive ~message_count
    ({ input_message_count; source_indices_by_wire_row } :
      Llm_provider.Request_wire_observer.message_rows) =
  let rec check_rows previous = function
    | [] -> true
    | [] :: _ -> false
    | (source :: group) :: rows -> check_source previous source group rows
  and check_source previous source group rows =
    source > previous && source < message_count
    && (match group with
        | [] -> check_rows source rows
        | next :: rest -> check_source source next rest rows)
  in
  input_message_count = message_count && check_rows (-1) source_indices_by_wire_row
;;

let save_reply_message_rows ~config ~keeper ~capture ~captured_at ~message_count
    (wire : Llm_provider.Request_wire_observer.observation) =
  match wire.message_rows with
  | Some rows when message_rows_match_archive ~message_count rows ->
    let contents =
      `Assoc
        [ "reply_capture_id", Keeper_reply_capture.id_to_json capture
        ; "body_sha256", `String wire.body_sha256
        ; "message_rows",
          Llm_provider.Request_wire_observer.message_rows_to_yojson rows
        ]
    in
    let store = Keeper_types_support.keeper_provider_input_message_rows_store config keeper in
    Dated_jsonl.append_at store ~ts:captured_at contents
  | None | Some _ -> ()
;;

let to_json snapshot =
  let ordinary =
    match snapshot.automatic_memory_digest with
    | None -> []
    | Some digest -> [ "automatic_memory_digest", ordinary_digest_to_json digest ]
  in
  let schema, automatic =
    match snapshot.automatic_world_recall, snapshot.automatic_memory_digest with
    | Some recall, _ ->
      "masc.provider-input-snapshot.v4",
      ("automatic_world_recall",
       world_recall_to_json ~index_key:"message_index" ~index:recall.world_message_index ~include_details:true recall)
      :: ordinary
    | None, Some _ -> "masc.provider-input-snapshot.v3", ordinary
    | None, None -> "masc.provider-input-snapshot.v2", []
  in
  let schema, automatic =
    match snapshot.reply_capture_id with
    | None -> schema, automatic
    | Some id -> "masc.provider-input-snapshot.v5",
      ("reply_capture_id", Keeper_reply_capture.id_to_json id) :: automatic
  in
  `Assoc
    ([ "schema", `String schema
    ; "keeper", `String snapshot.keeper
    ; "trace_id", `String snapshot.trace_id
    ; "absolute_turn", `Int snapshot.absolute_turn
    ; "turn_ref", Ids.Turn_ref.to_yojson snapshot.turn_ref
    ; "runtime_profile", `String snapshot.runtime_profile
    ; "captured_at", `Float snapshot.captured_at
    ; ( "wire"
      , Llm_provider.Request_wire_observer.observation_to_yojson
          { snapshot.wire with message_rows = None } )
    ; ( "reply_request_node_id"
      , match snapshot.reply_request_node_id with
        | Some node_id -> `String node_id
        | None -> `Null )
    ; ( "system_prompt"
      , match snapshot.system_prompt with
        | Some artifact -> artifact_to_json artifact
        | None -> `Null )
    ; "messages", `List (List.map message_to_json snapshot.messages)
    ; "tool_schemas", `List (List.map tool_schema_to_json snapshot.tool_schemas)
     ]
     @ automatic)
;;

let exact_fields expected fields =
  (* Each schema below lists distinct keys. Equal cardinality plus membership
     of every key also excludes unknown and duplicate fields, without building
     a filtered list for each key in every retained message and tool schema. *)
  List.length expected = List.length fields
  && List.for_all (fun name -> List.mem_assoc name fields) expected
;;

let field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error ("missing field " ^ name)
;;

let nonempty_string name = function
  | `String value when not (String.equal value "") -> Ok value
  | _ -> Error (name ^ " must be a non-empty string")
;;

let nonnegative_int name = function
  | `Int value when value >= 0 -> Ok value
  | _ -> Error (name ^ " must be a non-negative integer")
;;

let artifact_of_json = function
  | `Assoc fields when exact_fields [ "bytes"; "content_ref" ] fields ->
    let* bytes_json = field "bytes" fields in
    let* bytes = nonnegative_int "artifact.bytes" bytes_json in
    let* content_ref_json = field "content_ref" fields in
    let* content_ref = nonempty_string "artifact.content_ref" content_ref_json in
    Ok { art_bytes = bytes; art_content_ref = content_ref }
  | `Assoc _ -> Error "artifact fields are not exact"
  | _ -> Error "artifact must be an object"
;;

let indexed_list ~name decode values =
  let rec loop index reversed = function
    | [] -> Ok (List.rev reversed)
    | value :: rest ->
      let* item_index, item = decode value in
      if item_index <> index
      then Error (Printf.sprintf "%s index %d is not contiguous" name item_index)
      else loop (index + 1) (item :: reversed) rest
  in
  loop 0 [] values
;;

let stored_media_of_json = function
  | `List values ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        match Agent_core.History.stored_source_of_json value with
        | Agent_core.History.Decoded_stored_source { media_type; stored } ->
          loop ((media_type, stored) :: acc) rest
        | Invalid_stored_source error ->
          Error ("message.media: " ^ Agent_core.History.decode_error_to_string error)
        | Not_stored_source -> Error "message.media holds a value that is not a stored source"
    in
    loop [] values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
    Error "message.media must be a list"
;;

let message_origin_of_fields fields =
  match List.assoc_opt "origin" fields with
  | None -> Ok None
  | Some value ->
    let* origin = nonempty_string "message.origin" value in
    (match Agent_core.Types.message_origin_of_string origin with
     | Some origin -> Ok (Some origin)
     | None -> Error "message.origin is unknown")
;;

let exact_message_fields fields =
  let required = [ "index"; "role"; "artifact"; "media" ] in
  let expected = if List.mem_assoc "origin" fields then "origin" :: required else required in
  exact_fields expected fields
;;

let message_of_json = function
  | `Assoc fields when exact_message_fields fields ->
    let* index_json = field "index" fields in
    let* index = nonnegative_int "message.index" index_json in
    let* role_json = field "role" fields in
    let* role_text = nonempty_string "message.role" role_json in
    let* role =
      match Agent_core.Types.role_of_string role_text with
      | Some role -> Ok role
      | None -> Error "message.role is not a known provider role"
    in
    let* origin = message_origin_of_fields fields in
    let* artifact_json = field "artifact" fields in
    let* artifact = artifact_of_json artifact_json in
    let* media_json = field "media" fields in
    let* media = stored_media_of_json media_json in
    Ok
      ( index
      , { msg_index = index
        ; msg_role = role
        ; msg_origin = origin
        ; msg_artifact = artifact
        ; msg_media = media
        } )
  | `Assoc _ -> Error "message fields are not exact"
  | _ -> Error "message must be an object"
;;

let tool_schema_of_json = function
  | `Assoc fields when exact_fields [ "index"; "name"; "artifact" ] fields ->
    let* index_json = field "index" fields in
    let* index = nonnegative_int "tool_schema.index" index_json in
    let* name_json = field "name" fields in
    let* name = nonempty_string "tool_schema.name" name_json in
    let* artifact_json = field "artifact" fields in
    let* artifact = artifact_of_json artifact_json in
    Ok (index, { ts_index = index; ts_name = name; ts_artifact = artifact })
  | `Assoc _ -> Error "tool_schema fields are not exact"
  | _ -> Error "tool_schema must be an object"
;;

let list_field name decode fields =
  let* json = field name fields in
  match json with
  | `List values -> indexed_list ~name decode values
  | _ -> Error (name ^ " must be a list")
;;

let snapshot_fields =
  [ "schema"
  ; "keeper"
  ; "trace_id"
  ; "absolute_turn"
  ; "turn_ref"
  ; "runtime_profile"
  ; "captured_at"
  ; "wire"
  ; "system_prompt"
  ; "messages"
  ; "tool_schemas"
  ]

let ordinary_digest_of_json = function
  | `Assoc fields
    when exact_fields [ "message_index"; "snapshot_revision"; "snapshot_sha256"; "facts" ] fields ->
    let* index = field "message_index" fields in
    let* captured_message_index = nonnegative_int "automatic digest message index" index in
    let* revision = field "snapshot_revision" fields in
    let* snapshot_revision =
      match revision with
      | `Int positive when positive > 0 -> Ok positive
      | _ -> Error "automatic digest snapshot revision must be positive"
    in
    let* snapshot_hash = field "snapshot_sha256" fields in
    let* snapshot_hash = nonempty_string "automatic digest snapshot SHA-256" snapshot_hash in
    let* snapshot_sha256 = Agent_core.Checkpoint_objects.digest_of_hex snapshot_hash in
    let decode_id name fields =
      let* value = field name fields in
      match value with
      | `String id when Keeper_memory_os_types.is_ordinary_memory_id id -> Ok id
      | _ -> Error ("invalid automatic digest " ^ name)
    in
    let decode_fact = function
      | `Assoc fact_fields when exact_fields [ "memory_id"; "fact_version" ] fact_fields ->
        let* memory_id = decode_id "memory_id" fact_fields in
        let* fact_version = decode_id "fact_version" fact_fields in
        Ok ({ memory_id; fact_version } : Keeper_memory_os_recall.ordinary_fact)
      | _ -> Error "automatic digest fact fields are not exact"
    in
    let* fact_values = field "facts" fields in
    (match fact_values with
     | `List (_ :: _ as values) ->
       let rec decode_facts parsed = function
         | [] -> Ok (List.rev parsed)
         | value :: more ->
           let* fact = decode_fact value in
           decode_facts (fact :: parsed) more
       in
       let* facts = decode_facts [] values in
       let ids = List.map (fun (fact : Keeper_memory_os_recall.ordinary_fact) -> fact.memory_id) facts in
       if List.length (List.sort_uniq String.compare ids) <> List.length ids
       then Error "automatic digest repeats a memory ID"
       else Ok { captured_message_index; snapshot_revision; snapshot_sha256; facts }
     | _ -> Error "automatic digest must carry at least one fact")
  | _ -> Error "automatic digest fields are not exact"
;;

let world_recall_of_json = function
  | `Assoc fields when exact_fields [ "message_index"; "facts" ] fields ->
    let* index = field "message_index" fields in
    let* world_message_index = nonnegative_int "World recall message index" index in
    let fact_fields = [ "fact_id"; "claim"; "revision"; "updated_seq" ] in
    let decode_selection_use = function
      | None -> Ok None
      | Some (`String value) ->
        (match Keeper_workspace_memory_selection.use_of_string value with
         | Some _ as use -> Ok use
         | None -> Error "invalid World recall selection use")
      | Some _ -> Error "invalid World recall selection use"
    in
    let rec decode_facts parsed = function
      | [] -> Ok (List.rev parsed)
      | `Assoc fact :: rest
        when exact_fields fact_fields fact || exact_fields ("selection_use" :: fact_fields) fact ->
        let* fact_id = field "fact_id" fact in
        let* claim = field "claim" fact in
        let* revision = field "revision" fact in
        let* updated_seq = field "updated_seq" fact in
        let* selection_use = decode_selection_use (List.assoc_opt "selection_use" fact) in
        (match fact_id, claim, revision, updated_seq with
         | `String fact_id, `String claim, `Int revision, `Int updated_seq
           when World_memory_types.is_world_fact_id fact_id
                && String.trim claim <> "" && revision > 0 && updated_seq > 0 ->
           let fact : Keeper_workspace_memory_host_recall.delivered_fact =
             { fact_id; claim; revision; updated_seq; selection_use }
           in
           decode_facts (fact :: parsed) rest
         | _, _, _, _ -> Error "invalid World recall fact")
      | _ :: _ -> Error "World recall fact fields are not exact"
    in
    let* fact_values = field "facts" fields in
    (match fact_values with
     | `List (_ :: _ as values) ->
       let* world_facts = decode_facts [] values in
       let ids = List.map (fun (fact : Keeper_workspace_memory_host_recall.delivered_fact) -> fact.fact_id) world_facts in
       if List.length (List.sort_uniq String.compare ids) <> List.length ids
       then Error "World recall repeats a fact ID"
       else Ok { world_message_index; world_facts }
     | _ -> Error "World recall must carry at least one fact")
  | _ -> Error "World recall fields are not exact"
;;

let of_json = function
  | `Assoc fields ->
    let* schema_json = field "schema" fields in
    let* schema = nonempty_string "schema" schema_json in
    let bound_fields = "reply_request_node_id" :: snapshot_fields in
    let read_reply_node () =
      let* value = field "reply_request_node_id" fields in
      match value with
      | `Null -> Ok None
      | value -> nonempty_string "reply_request_node_id" value |> Result.map Option.some
    in
    let read_ordinary () =
      let* digest = field "automatic_memory_digest" fields in
      ordinary_digest_of_json digest
    in
    let* reply_capture_id, fields, schema =
      if String.equal schema "masc.provider-input-snapshot.v5" then
        let* id_json = field "reply_capture_id" fields in
        let* id = Keeper_reply_capture.id_of_json id_json in
        let fields = List.remove_assoc "reply_capture_id" fields in
        let shape =
          if List.mem_assoc "automatic_world_recall" fields then "masc.provider-input-snapshot.v4"
          else if List.mem_assoc "automatic_memory_digest" fields then "masc.provider-input-snapshot.v3"
          else "masc.provider-input-snapshot.v2"
        in
        Ok (Some id, fields, shape)
      else Ok (None, fields, schema)
    in
    let* reply_request_node_id, automatic_memory_digest, automatic_world_recall =
      match schema with
      | "masc.provider-input-snapshot.v1" when exact_fields snapshot_fields fields ->
        Ok (None, None, None)
      | "masc.provider-input-snapshot.v2" when exact_fields bound_fields fields ->
        let* node = read_reply_node () in
        Ok (node, None, None)
      | "masc.provider-input-snapshot.v3"
        when exact_fields ("automatic_memory_digest" :: bound_fields) fields ->
        let* node = read_reply_node () in
        (match node with
         | None -> Error "automatic digest needs a bound reply request"
         | Some _ ->
           let* digest = read_ordinary () in
           Ok (node, Some digest, None))
      | "masc.provider-input-snapshot.v4" ->
        let has_ordinary = List.mem_assoc "automatic_memory_digest" fields in
        let required = "automatic_world_recall" :: bound_fields in
        let required = if has_ordinary then "automatic_memory_digest" :: required else required in
        if not (exact_fields required fields) then Error "snapshot fields are not exact"
        else
          let* node = read_reply_node () in
          (match node with
           | None -> Error "World recall needs a bound reply request"
           | Some _ ->
             let* recall = field "automatic_world_recall" fields in
             let* recall = world_recall_of_json recall in
             let* ordinary = if has_ordinary then Result.map Option.some (read_ordinary ()) else Ok None in
             Ok (node, ordinary, Some recall))
      | "masc.provider-input-snapshot.v1"
      | "masc.provider-input-snapshot.v2"
      | "masc.provider-input-snapshot.v3" ->
        Error "snapshot fields are not exact"
      | unknown -> Error ("unknown schema " ^ unknown)
    in
    let* () =
      match reply_capture_id, reply_request_node_id with
      | Some _, None -> Error "reply capture needs a bound request node"
      | (Some _ | None), Some _ | None, None -> Ok ()
    in
    let* keeper_json = field "keeper" fields in
    let* keeper = nonempty_string "keeper" keeper_json in
    let* trace_json = field "trace_id" fields in
    let* trace_id = nonempty_string "trace_id" trace_json in
    let* absolute_turn_json = field "absolute_turn" fields in
    let* absolute_turn = nonnegative_int "absolute_turn" absolute_turn_json in
    let* turn_ref_json = field "turn_ref" fields in
    let* turn_ref =
      match Ids.Turn_ref.of_yojson turn_ref_json with
      | Ok turn_ref -> Ok turn_ref
      | Error detail -> Error detail
    in
    let expected_turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
    let* () =
      if Ids.Turn_ref.equal turn_ref expected_turn_ref
      then Ok ()
      else Error "turn_ref does not match trace_id and absolute_turn"
    in
    let* runtime_json = field "runtime_profile" fields in
    let* runtime_profile = nonempty_string "runtime_profile" runtime_json in
    let* captured_at_json = field "captured_at" fields in
    let* captured_at =
      match captured_at_json with
      | `Float value when Float.is_finite value && value >= 0. -> Ok value
      | `Int value when value >= 0 -> Ok (Float.of_int value)
      | _ -> Error "captured_at must be a non-negative finite number"
    in
    let* wire_json = field "wire" fields in
    let* wire =
      match Llm_provider.Request_wire_observer.observation_of_yojson wire_json with
      | Ok wire -> Ok wire
      | Error detail -> Error detail
    in
    let* system_prompt_json = field "system_prompt" fields in
    let* system_prompt =
      match system_prompt_json with
      | `Null -> Ok None
      | json -> Result.map Option.some (artifact_of_json json)
    in
    let* messages = list_field "messages" message_of_json fields in
    let* () =
      match automatic_memory_digest with
      | None -> Ok ()
      | Some digest ->
        (match List.nth_opt messages digest.captured_message_index with
         | Some message -> (
             match message.msg_role with
             | Agent_core.Types.User -> Ok ()
             | System | Assistant | Tool ->
               Error "automatic digest must name a captured user message")
         | None -> Error "automatic digest must name a captured user message")
    in
    let* () =
      match automatic_world_recall with
      | None -> Ok ()
      | Some recall ->
        (match List.nth_opt messages recall.world_message_index with
         | Some message -> (
             match message.msg_role with
             | Agent_core.Types.User -> Ok ()
             | System | Assistant | Tool ->
               Error "World recall must name a captured user message")
         | None -> Error "World recall must name a captured user message")
    in
    let* tool_schemas = list_field "tool_schemas" tool_schema_of_json fields in
    Ok
      { keeper
      ; trace_id
      ; absolute_turn
      ; turn_ref
      ; runtime_profile
      ; captured_at
      ; wire
      ; reply_request_node_id
      ; reply_capture_id
      ; automatic_memory_digest
      ; automatic_world_recall
      ; system_prompt
      ; messages
      ; tool_schemas
      }
  | _ -> Error "snapshot must be an object"
;;

let reusable_artifacts snapshot =
  let add reusable artifact =
    match Tool_output.decode_from_agent_core artifact.art_content_ref with
    | Tool_output.Decoded reference when reference.bytes = artifact.art_bytes ->
      Artifact_map.add (reference.sha256, reference.mime) artifact reusable
    | Tool_output.Decoded _
    | Tool_output.Not_marker
    | Tool_output.Invalid_marker _ -> reusable
  in
  let reusable =
    match snapshot.system_prompt with
    | Some artifact -> add Artifact_map.empty artifact
    | None -> Artifact_map.empty
  in
  let reusable =
    List.fold_left
      (fun reusable message -> add reusable message.msg_artifact)
      reusable
      snapshot.messages
  in
  List.fold_left
    (fun reusable tool -> add reusable tool.ts_artifact)
    reusable
    snapshot.tool_schemas
;;

let snapshot_of_recent_entry = function
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
    Error
      (Malformed_snapshot
         (Printf.sprintf
            "%s:%s: %s"
            path
            (Option.fold ~none:"?" ~some:string_of_int line_number)
            detail))
  | Dated_jsonl.Parsed json ->
    Result.map_error (fun detail -> Malformed_snapshot detail) (of_json json)
;;

let latest_snapshot_for_reuse store =
  match Dated_jsonl.find_latest_entry_result store (fun entry ->
    Some (snapshot_of_recent_entry entry)) with
  | Error error -> Error (Store_read_failed error)
  | Ok None -> Ok None
  | Ok (Some (Ok snapshot)) -> Ok (Some snapshot)
  | Ok (Some (Error error)) -> Error error
;;

(* What the pool computes for one artifact: the bytes and their digest. The
   digest is a C routine that does not yield, and a turn's snapshot hashes
   every message in the request; until 2026-09-05 that ran on the main
   domain once per turn (RFC main-domain-scheduler-latency section 8.8). *)
type payload = Tool_blob_store.prepared_payload

let payload_bytes = Tool_blob_store.prepared_bytes
let payload_sha256 = Tool_blob_store.prepared_sha256

let payload_of_string payload_bytes =
  Tool_blob_store.prepare_payload ~bytes:payload_bytes
;;

let message_payload (message : Agent_core.Types.message) =
  Keeper_context_core_message_json.message_to_json message
  |> Yojson.Safe.to_string
  |> payload_of_string
;;

let tool_schema_payload (tool : Agent_core.Tool.t) =
  let json = Agent_core.Tool.schema_to_json tool in
  Schema_observation.encode
    ~site:Provider_snapshot_encode ~schema:tool.Agent_core.Tool.schema
    (fun () -> Yojson.Safe.to_string json)
  |> payload_of_string
;;

let store_artifact store ~reusable ~mime payload =
  let bytes_length = String.length (payload_bytes payload) in
  let sha256 = payload_sha256 payload in
  match Artifact_map.find_opt (sha256, mime) reusable with
  | Some artifact when artifact.art_bytes = bytes_length -> artifact, reusable
  | Some _ | None ->
    let reference =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Tool_blob_store.put_prepared_durable_reuse store ~payload ~mime)
    in
    let reference = Tool_output.with_preview reference "" in
    let artifact =
      { art_bytes = bytes_length
      ; art_content_ref =
          Tool_output.encode_for_agent_core (Tool_output.Stored reference)
      }
    in
    artifact, Artifact_map.add (sha256, mime) artifact reusable
;;

let write_best_effort
      ~(config : Workspace.config)
      ~keeper
      ~trace_id
      ~absolute_turn
      ~runtime_profile
      ~wire
      ~reply_request_node_id
      ~automatic_memory_digest
      ~automatic_world_recall
      ~system_prompt
      ~messages
      ~tools
  =
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let automatic_world_recall =
    match reply_request_node_id with Some _ -> automatic_world_recall | None -> None
  in
  let committed_reply = ref None in
  let write () =
    (* Serialising and hashing every message and tool schema is pure, so the
       CPU pool does it. Reuse lookup, map updates and the append stay on
       this fiber; each new blob's addressing and durable put use the IO pool. *)
    let work = Schema_observation.capture (fun () ->
      Schema_observation.measure ~site:Worker_work (fun () ->
        let automatic_memory_digest =
          match reply_request_node_id, automatic_memory_digest with
          | Some _, Some { bound_message_index; source } ->
            Some { captured_message_index = bound_message_index
                 ; snapshot_revision = source.snapshot_revision
                 ; snapshot_sha256 = source.snapshot_digest ()
                 ; facts = source.facts
                 }
          | None, _ | Some _, None -> None
        in
        ( (if String.equal system_prompt "" then None else Some (payload_of_string system_prompt))
        , List.map message_payload messages
        , List.map tool_schema_payload tools
        , automatic_memory_digest )))
    in
    let system_payload, message_payloads, tool_payloads, automatic_memory_digest =
      Schema_observation.measure ~site:Worker_queue_and_await
        (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work)
    in
    let blob_store = Tool_blob_store.create ~base_path:config.base_path in
    let reusable =
      let store = Keeper_types_support.keeper_provider_input_store config keeper in
      match latest_snapshot_for_reuse store with
      | Ok (Some snapshot) -> reusable_artifacts snapshot
      | Ok None -> Artifact_map.empty
      | Error error ->
        Log.Keeper.warn
          ~keeper_name:keeper
          "provider-input artifact reuse unavailable: %s"
          (read_error_to_string error);
        Artifact_map.empty
    in
    let system_prompt, reusable =
      match system_payload with
      | None -> None, reusable
      | Some payload ->
        let artifact, reusable =
          store_artifact
            blob_store
            ~reusable
            (* No space: the agent-core blob marker is space-delimited, so a
               spaced mime parameter breaks decode_from_agent_core (#32332),
               and make_artifact_ref now rejects such a media type outright
               rather than writing a marker that cannot be read back. *)
            ~mime:"text/plain;charset=utf-8"
            payload
        in
        Some artifact, reusable
    in
    let (reusable, _), messages =
      List.fold_left_map
        (fun (reusable, index) ((message : Agent_core.Types.message), payload) ->
           let artifact, reusable =
             store_artifact
               blob_store
               ~reusable
               ~mime:"application/vnd.masc.provider-input-message+json"
               payload
           in
           ( (reusable, index + 1)
           , { msg_index = index
             ; msg_role = message.role
             ; msg_origin = Some message.origin
             ; msg_artifact = artifact
             ; msg_media = List.concat_map Agent_core.History.stored_media message.content
             } ))
        (reusable, 0)
        (List.combine messages message_payloads)
    in
    let _, tool_schemas =
      List.fold_left_map
        (fun (reusable, index) ((tool : Agent_core.Tool.t), payload) ->
           let artifact, reusable =
             store_artifact
               blob_store
               ~reusable
               ~mime:"application/vnd.masc.provider-input-tool-schema+json"
               payload
           in
           ( reusable, index + 1 )
           , { ts_index = index
             ; ts_name = tool.schema.name
             ; ts_artifact = artifact
             })
        (reusable, 0)
        (List.combine tools tool_payloads)
    in
    let reply_capture_id = Option.map (fun _ -> Keeper_reply_capture.mint_id ()) reply_request_node_id in
    let snapshot =
      { keeper
      ; trace_id
      ; absolute_turn
      ; turn_ref
      ; runtime_profile
      ; captured_at = Time_compat.now ()
      ; wire
      ; reply_request_node_id
      ; reply_capture_id
      ; automatic_memory_digest
      ; automatic_world_recall
      ; system_prompt
      ; messages
      ; tool_schemas
      }
    in
    Dated_jsonl.append_notifying_commit ~ts:snapshot.captured_at
      (Keeper_types_support.keeper_provider_input_store config keeper)
      (to_json snapshot)
      ~on_committed:(fun () -> committed_reply := reply_capture_id);
    Option.iter (fun capture ->
      save_reply_message_rows ~config ~keeper ~capture ~captured_at:snapshot.captured_at
        ~message_count:(List.length messages) wire)
      reply_capture_id
  in
  match write () with
  | () -> !committed_reply
  | exception (Eio.Cancel.Cancelled _ as error) -> raise error
  | exception exn ->
    Log.Keeper.warn
      ~keeper_name:keeper
      "provider-input snapshot write failed trace=%s turn=%d: %s"
      trace_id
      absolute_turn
      (Printexc.to_string exn);
    !committed_reply
;;

let find_snapshot ?id ~config ~keeper turn_ref =
  if not (Keeper_config.validate_name keeper)
  then Error (Unknown_keeper keeper)
  else
    let store = Keeper_types_support.keeper_provider_input_store config keeper in
    let wanted_trace = Ids.Turn_ref.trace_id turn_ref in
    let wanted_turn = Ids.Turn_ref.absolute_turn turn_ref in
    let wanted_capture = Option.map Keeper_reply_capture.id_to_json id in
    let may_match entry =
      match entry with
      | Dated_jsonl.Malformed_json _ -> true
      | Dated_jsonl.Parsed json ->
        (match wanted_capture, json with
         | Some capture, `Assoc fields ->
           List.exists (fun (key, value) -> String.equal key "reply_capture_id" && value = capture) fields
         | _ -> true)
    in
    match
      Dated_jsonl.find_latest_entry_result store (fun entry ->
        if not (may_match entry) then None
        else match snapshot_of_recent_entry entry with
        | Error error -> Some (Error error)
        | Ok snapshot
          when Ids.Turn_ref.equal snapshot.turn_ref turn_ref
               && String.equal snapshot.keeper keeper
               && (match id, snapshot.reply_capture_id with
                   | None, _ -> true
                   | Some expected, Some actual -> Keeper_reply_capture.equal_id expected actual
                   | Some _, None -> false) ->
          Some (Ok snapshot)
        | Ok snapshot
          when Option.is_none id
               && String.equal snapshot.trace_id wanted_trace
               && snapshot.absolute_turn < wanted_turn ->
          (* A trace appends its turns in order, so the entries before this one
             are older turns of it: the turn asked for was never written here.
             Reading on would decode every remaining snapshot, and a live
             store is 79-231 MB of them. *)
          Some (Error (Snapshot_not_found turn_ref))
        | Ok _ -> None)
    with
    | Error error -> Error (Store_read_failed error)
    | Ok None -> Error (Snapshot_not_found turn_ref)
    | Ok (Some result) -> result
;;

let artifact_reference artifact =
  match Tool_output.decode_from_agent_core artifact.art_content_ref with
  | Tool_output.Decoded reference when reference.bytes = artifact.art_bytes ->
    Ok reference
  | Tool_output.Decoded reference ->
    Error
      (Invalid_artifact_reference
         (Printf.sprintf
            "declared bytes %d do not match marker bytes %d"
            artifact.art_bytes
            reference.bytes))
  | Tool_output.Not_marker ->
    Error (Invalid_artifact_reference "value is not an artifact marker")
  | Tool_output.Invalid_marker { detail } ->
    Error (Invalid_artifact_reference detail)
;;

let fetch_artifact store artifact =
  let* reference = artifact_reference artifact in
  match Tool_blob_store.fetch store ~sha256:reference.sha256 with
  | Error error ->
    Error
      (Artifact_read_failed (Tool_blob_store.fetch_error_to_string error))
  | Ok None -> Error (Artifact_missing reference.sha256)
  | Ok (Some content) when String.length content = artifact.art_bytes ->
    Ok (reference.sha256, content)
  | Ok (Some content) ->
    Error
      (Artifact_length_mismatch
         { sha256 = reference.sha256
         ; expected = artifact.art_bytes
         ; actual = String.length content
         })
;;

let part_artifacts snapshot =
  let system_prompt =
    match snapshot.system_prompt with
    | None -> []
    | Some artifact -> [ System_prompt, artifact ]
  in
  let messages =
    List.map
      (fun message ->
         Message { role = message.msg_role; origin = message.msg_origin },
         message.msg_artifact)
      snapshot.messages
  in
  let tool_schemas =
    List.map
      (fun tool -> Tool_schema { name = tool.ts_name }, tool.ts_artifact)
      snapshot.tool_schemas
  in
  List.mapi
    (fun index (kind, artifact) -> index, kind, artifact)
    (system_prompt @ messages @ tool_schemas)
;;

(* The digest comes from the row's artifact marker, so listing a request reads
   no blob. A request of 212 messages and 57 tool schemas used to read, hash
   and parse every one of them to answer a list (#37752). *)
let rec parts_of reversed = function
  | [] -> Ok (List.rev reversed)
  | (index, kind, artifact) :: rest ->
    let* reference = artifact_reference artifact in
    parts_of
      ({ part_index = index
       ; part_kind = kind
       ; part_bytes = artifact.art_bytes
       ; part_sha256 = reference.sha256
       }
       :: reversed)
      rest
;;

let manifest_of_snapshot snapshot =
  let* parts = parts_of [] (part_artifacts snapshot) in
  Ok { mf_snapshot = snapshot; mf_parts = parts }
;;

let read_manifest ~config ~keeper ~turn_ref =
  let* snapshot = find_snapshot ~config ~keeper turn_ref in
  manifest_of_snapshot snapshot
;;

let read_reply_manifest ~config ~keeper ~turn_ref ~id =
  let* snapshot = find_snapshot ~id ~config ~keeper turn_ref in
  manifest_of_snapshot snapshot
;;

let read_reply_message_rows ~config manifest =
  let snapshot = manifest.mf_snapshot in
  Option.bind snapshot.reply_capture_id (fun capture ->
    let store =
      Keeper_types_support.keeper_provider_input_message_rows_store config snapshot.keeper
    in
    let capture_json = Keeper_reply_capture.id_to_json capture in
    let find = function
      | Dated_jsonl.Parsed (`Assoc fields)
        when List.assoc_opt "reply_capture_id" fields = Some capture_json ->
        let rows =
          if exact_fields [ "reply_capture_id"; "body_sha256"; "message_rows" ] fields
             && List.assoc_opt "body_sha256" fields = Some (`String snapshot.wire.body_sha256)
          then Option.bind (List.assoc_opt "message_rows" fields) (fun json ->
            match Llm_provider.Request_wire_observer.message_rows_of_yojson json with
            | Ok rows when message_rows_match_archive ~message_count:(List.length snapshot.messages) rows ->
              Some rows
            | Ok _ | Error _ -> None)
          else None
        in
        Some rows
      | Dated_jsonl.Parsed _ | Dated_jsonl.Malformed_json _ -> None
    in
    match Dated_jsonl.find_latest_entry_on_day_result store ~ts:snapshot.captured_at find with
    | Ok (Some rows) -> rows
    | Ok None | Error _ -> None
    | exception (Invalid_argument _ | Unix.Unix_error _ | Stack_overflow) -> None)
;;

(* Only a part this row lists is read. The blob store is shared by the whole
   workspace, so a digest alone must not open any blob in it. *)
let read_snapshot_part ~(config : Workspace.config) ~index snapshot =
  match
    List.find_opt
      (fun (candidate, _, _) -> candidate = index)
      (part_artifacts snapshot)
  with
  | None -> Error (Part_not_found { turn_ref = snapshot.turn_ref; index })
  | Some (index, kind, artifact) ->
    let store = Tool_blob_store.create ~base_path:config.base_path in
    let* sha256, text = fetch_artifact store artifact in
    Ok
      { pc_keeper = snapshot.keeper
      ; pc_turn_ref = snapshot.turn_ref
      ; pc_part =
          { part_index = index
          ; part_kind = kind
          ; part_bytes = artifact.art_bytes
          ; part_sha256 = sha256
          }
      ; pc_text = text
      }
;;

let read_part ~config ~keeper ~turn_ref ~index =
  let* snapshot = find_snapshot ~config ~keeper turn_ref in
  read_snapshot_part ~config ~index snapshot
;;

let read_manifest_part ~config ~keeper ~turn_ref ~index manifest =
  let snapshot = manifest.mf_snapshot in
  if String.equal snapshot.keeper keeper && Ids.Turn_ref.equal snapshot.turn_ref turn_ref
  then read_snapshot_part ~config ~index snapshot
  else Error (Malformed_snapshot "manifest does not belong to the requested Keeper turn")
;;

let manifest_schema = "masc.provider-input-manifest.v1"
let part_schema = "masc.provider-input-part.v1"

let part_to_json ~include_message_origin part =
  let kind =
    match part.part_kind with
    | System_prompt -> [ "kind", `String "system_prompt" ]
    | Message { role; origin } ->
      [
        "kind", `String "message"
      ; "role", `String (Agent_core.Types.role_to_string role)
      ]
      @ (if include_message_origin then message_origin_fields origin else [])
    | Tool_schema { name } -> [ "kind", `String "tool_schema"; "name", `String name ]
  in
  `Assoc
    (("index", `Int part.part_index)
     :: kind
     @ [ "bytes", `Int part.part_bytes; "sha256", `String part.part_sha256 ])
;;

(* The manifest is an HTTP answer, so its [wire] is written field by field.
   The observation's derived encoder writes the constant constructor of
   [phase] as a one-element list, ["Pre_dispatch_serialization"]: that is how
   a row is stored, and [of_json] reads it back, but a client reading the
   answer expects a string, and both clients refused every real manifest for
   it. The record pattern names every field, so a field added to the
   observation fails to build here until it is given its public name. *)
let public_phase : Llm_provider.Request_wire_observer.phase -> string = function
  | Llm_provider.Request_wire_observer.Pre_dispatch_serialization ->
    "Pre_dispatch_serialization"
;;

let public_wire_to_json
    { Llm_provider.Request_wire_observer.phase
    ; capture_id
    ; provider
    ; model
    ; http_codec
    ; stream
    ; body_bytes
    ; body_sha256
    ; message_rows = _
    }
  =
  `Assoc
    [ "phase", `String (public_phase phase)
    ; "capture_id", (match capture_id with None -> `Null | Some id -> `String id)
    ; "provider", `String provider
    ; "model", `String model
    ; "http_codec", `String http_codec
    ; "stream", `Bool stream
    ; "body_bytes", `Int body_bytes
    ; "body_sha256", `String body_sha256
    ]
;;

let manifest_to_json
      ?(include_reply_evidence = false)
      ?(include_message_origin = false)
      ?wire_message_rows
      manifest
  =
  let snapshot = manifest.mf_snapshot in
  let prefix = if Option.is_some snapshot.system_prompt then 1 else 0 in
  let reply_request =
    match include_reply_evidence, snapshot.reply_request_node_id with
    | true, Some node_id -> [ "reply_request", `Assoc [ "node_id", `String node_id ] ]
    | false, _ | true, None -> [] in
  let wire_message_rows =
    match include_reply_evidence, wire_message_rows with
    | true, Some (rows : Llm_provider.Request_wire_observer.message_rows) ->
      [ "wire_message_rows",
        `List (List.map (fun group -> `List (List.map (fun index -> `Int index) group))
          rows.source_indices_by_wire_row) ]
    | false, _ | true, None -> []
  in
  let automatic =
    match include_reply_evidence, snapshot.automatic_memory_digest with
    | true, Some digest ->
      [ "automatic_memory_digest",
        `Assoc (("part_index", `Int (prefix + digest.captured_message_index))
                :: ordinary_digest_summary digest)
      ]
    | false, _ | true, None -> []
  in
  let automatic_world =
    match include_reply_evidence, snapshot.automatic_world_recall with
    | true, Some recall ->
      [ "automatic_world_recall",
        world_recall_to_json ~index_key:"part_index" ~index:(prefix + recall.world_message_index)
          ~include_details:false recall ]
    | false, _ | true, None -> []
  in
  `Assoc
    ([ "schema", `String manifest_schema
     ; "keeper", `String snapshot.keeper
     ; "trace_id", `String snapshot.trace_id
     ; "absolute_turn", `Int snapshot.absolute_turn
     ; "turn_ref", Ids.Turn_ref.to_yojson snapshot.turn_ref
     ; "runtime_profile", `String snapshot.runtime_profile
     ; "captured_at", `Float snapshot.captured_at
     ; "wire", public_wire_to_json snapshot.wire
     ; "parts", `List (List.map (part_to_json ~include_message_origin) manifest.mf_parts)
     ]
     @ reply_request
     @ wire_message_rows
     @ automatic
     @ automatic_world)
;;

let part_content_to_json ?memory_search_tool_use_id ?(include_message_origin = false) content =
  `Assoc
    ([ "schema", `String part_schema
    ; "keeper", `String content.pc_keeper
    ; "turn_ref", Ids.Turn_ref.to_yojson content.pc_turn_ref
    ; "part", part_to_json ~include_message_origin content.pc_part
    ; "text", `String content.pc_text
    ] @ Option.to_list (Option.map (fun id -> "memory_search_tool_use_id", `String id) memory_search_tool_use_id))
;;
