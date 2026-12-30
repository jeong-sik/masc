module Archive = Keeper_provider_input_snapshot
module Capture = Keeper_reply_capture
module Projection = Keeper_projection_change
module Reading = Keeper_cache_outcome_reading
module Turn = Ids.Turn_ref

type digests =
  { system : Agent_core_sha256.t option
  ; request : Projection.request_digests
  }

let digests_of_parts parts =
  let system =
    List.find_map
      (fun (part : Archive.part) ->
         match part.part_kind with
         | Archive.System_prompt -> Some part.part_sha256
         | Message _ | Tool_schema _ -> None)
      parts
  in
  Result.map (fun request -> { system; request }) (Projection.digests_of_parts parts)
;;

type change =
  { system_changed : bool
  ; tools_changed : bool
  ; messages : Message_list_change.t
  }

let difference ~earlier ~current =
  let previous = earlier.request in
  { system_changed = not (Option.equal Agent_core_sha256.equal earlier.system current.system)
  ; tools_changed = Projection.tool_schemas_differ ~previous ~current:current.request
  ; messages = Projection.compare_messages ~previous ~current:current.request
  }
;;

let compared { system_changed; tools_changed; messages } =
  Reading.Compared { system_changed; tools_changed; messages }
;;

let compare_archives ~earlier ~current = compared (difference ~earlier ~current)

type observation =
  { earlier_id : Capture.id
  ; earlier_turn : Turn.t
  ; current_turn : Turn.t
  ; runtime_id : string
  ; change : change
  }

type t =
  { id : Capture.id
  ; observation : observation option
  }

let unpaired id = { id; observation = None }
let id t = t.id

(* The canonical archive omits an empty system prompt. The payload encoders
   for messages and tools are shared with [Projection.digest_request]. *)
let measure ~system_prompt ~messages ~tools previous =
  let open Option.Syntax in
  let* earlier = Result.to_option (digests_of_parts previous.Archive.mf_parts) in
  let system =
    if String.equal system_prompt "" then None else Some (Agent_core_sha256.digest_string system_prompt)
  in
  let request, _ =
    Projection.digest_request ~seen:(Projection.create_digest_memo ()) ~tools ~messages
  in
  Some (difference ~earlier ~current:{ system; request })
;;

let observe ~config ~keeper ~runtime_id ~turn_ref ~system_prompt ~messages ~tools id =
  let observation () =
    match Archive.latest_manifest ~config ~keeper with
    | Error error ->
      Log.Keeper.warn ~keeper_name:keeper "cache comparison: %s" (Archive.read_error_to_string error);
      None
    | Ok None -> None
    | Ok (Some previous) ->
      let snapshot = previous.Archive.mf_snapshot in
      let open Option.Syntax in
      let* earlier_id = snapshot.reply_capture_id in
      let earlier_turn = snapshot.turn_ref in
      if not (String.equal runtime_id snapshot.runtime_profile)
         || Turn.absolute_turn earlier_turn >= Turn.absolute_turn turn_ref
         || Capture.equal_id id earlier_id
      then None
      else
        let work = Schema_observation.capture (fun () ->
          measure ~system_prompt ~messages ~tools previous)
        in
        let* change = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ work in
        Some { earlier_id; earlier_turn; current_turn = turn_ref; runtime_id; change }
  in
  match observation () with
  | observation -> { id; observation }
  | exception exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | exception exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Log.Keeper.warn ~keeper_name:keeper "cache comparison unavailable: %s" (Printexc.to_string exn);
    unpaired id
;;

let for_pair ~(earlier : Reading.request) ~earlier_capture
      ~(current : Reading.request) ~current_capture =
  let per_request (r : Reading.request) =
    match r.scope with
    | Per_request -> true
    | Turn_total | Conversation_cumulative | Usage_scope_unavailable -> false
  in
  match current_capture.observation with
  | Some proof
    when per_request earlier && per_request current
         && Capture.equal_id earlier_capture.id proof.earlier_id
         && not (Capture.equal_id earlier_capture.id current_capture.id)
         && Turn.equal earlier.turn_ref proof.earlier_turn
         && Turn.equal current.turn_ref proof.current_turn
         && String.equal earlier.runtime_id proof.runtime_id
         && String.equal current.runtime_id proof.runtime_id ->
    Some (compared proof.change)
  | Some _ | None -> None
;;

let capture_key = "request_capture_id"
let change_key = "request_prefix_change"

let fields t =
  let id = Capture.id_to_json t.id in
  let capture = capture_key, id in
  match t.observation with
  | None -> [ capture ]
  | Some observation ->
    let { earlier_id; earlier_turn; current_turn; runtime_id; change } = observation in
    let payload =
      `Assoc
        [ "earlier_id", Capture.id_to_json earlier_id
        ; "earlier_turn", Turn.to_yojson earlier_turn
        ; "current_id", id
        ; "current_turn", Turn.to_yojson current_turn
        ; "runtime_id", `String runtime_id
        ; "system_changed", `Bool change.system_changed
        ; "tools_changed", `Bool change.tools_changed
        ; "messages", Message_list_change.to_json change.messages
        ]
    in
    [ capture; change_key, payload ]
;;

(* A damaged optional comparison is a gap. Keep the original reservation so
   an independently bound archive can still answer. *)
let read_change id (json : Yojson.Safe.t) =
  let open Option.Syntax in
  let* fields = match json with `Assoc fields -> Some fields | _ -> None in
  let member key = String_assoc.unique key fields in
  let decode key read =
    let* value = member key in
    Result.to_option (read value)
  in
  let boolean = function `Bool b -> Ok b | _ -> Error "expected boolean" in
  let* earlier_id = decode "earlier_id" Capture.id_of_json in
  let* current_id = decode "current_id" Capture.id_of_json in
  let* earlier_turn = decode "earlier_turn" Turn.of_yojson in
  let* current_turn = decode "current_turn" Turn.of_yojson in
  let* runtime_id =
    match member "runtime_id" with
    | Some (`String s) when String.trim s <> "" -> Some s
    | Some _ | None -> None
  in
  let* system_changed = decode "system_changed" boolean in
  let* tools_changed = decode "tools_changed" boolean in
  let* messages = decode "messages" Message_list_change.of_json in
  if not (Capture.equal_id current_id id)
     || Capture.equal_id earlier_id id
     || Turn.absolute_turn earlier_turn >= Turn.absolute_turn current_turn
  then None
  else
    Some { earlier_id; earlier_turn; current_turn; runtime_id
         ; change = { system_changed; tools_changed; messages } }
;;

let of_fields fields =
  match String_assoc.find capture_key fields with
  | String_assoc.Missing | One `Null -> Ok None
  | Duplicate -> Error "cost row request_capture_id must be unique"
  | One value ->
    let open Result.Syntax in
    let* id = Capture.id_of_json value in
    let observation = Option.bind (String_assoc.unique change_key fields) (read_change id) in
    Ok (Some { id; observation })
;;
