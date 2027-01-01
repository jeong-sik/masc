module Http = Http_server_eio
module Source = Keeper_tool_result_source
module Receipt = Keeper_memory_write_receipt
module History = Keeper_memory_replacement
module Turns = Keeper_memory_replacement_turns
module Capture = Keeper_prompt_capture
module Writers = Keeper_memory_writers

open Result.Syntax

type request =
  { turn_ref : Ids.Turn_ref.t
  ; execution_id : string
  ; cursor : string option
  }

type error = Bad_request | Missing | Conflict | Unavailable

let parse req =
  let fields = Uri.query (Uri.of_string req.Httpun.Request.target) in
  let allowed = ["turn_ref"; "execution_id"; "cursor"; "expected_base_path"; "expected_masc_root"] in
  let valid (key, values) =
    List.mem key allowed && List.compare_length_with values 1 = 0
    && List.length (List.filter (fun (name, _) -> String.equal key name) fields) = 1
  in
  let param key = match List.assoc_opt key fields with Some [s] -> Some s | _ -> None in
  let canonical s = not (String.equal s "") && String.equal s (String.trim s) in
  if not (List.for_all valid fields) then Error Bad_request
  else
    match param "turn_ref", param "execution_id", param "cursor" with
    | Some raw, Some execution_id, cursor when canonical execution_id && Option.for_all canonical cursor ->
      (match Ids.Turn_ref.of_string raw with
       | Some turn_ref when String.equal raw (Ids.Turn_ref.to_string turn_ref) ->
         Ok { turn_ref; execution_id; cursor }
       | None | Some _ -> Error Bad_request)
    | _ -> Error Bad_request
;;

let write_tool name =
  (* The execution predates the current model's visibility and schema
     checks. Match the operation's registered names, never today's menu. *)
  match Keeper_tool_descriptor.find_id "keeper.memory.write" with
  | Some descriptor -> List.mem name (Keeper_tool_descriptor.registered_names descriptor)
  | None -> false
;;

let receipt ~keeper (request : request) rows =
  let* call =
    Source.invocation ~keeper ~execution_id:(Ids.Execution_id.of_string request.execution_id) ~rows
    |> Result.map_error (function
      | Source.Execution_missing -> Missing
      | Execution_ambiguous | Invalid_execution _ | Turn_mismatch _ | Invalid_run _
      | Invalid_occurrence _ | Result_missing -> Conflict)
  in
  if not (Ids.Turn_ref.equal (Source.turn_ref call) request.turn_ref) then Error Conflict
  else
    match rows with
    | [(`Assoc fields as raw)]
      when Result.is_ok (Keeper_memory_os_types.exact_field_names_result (List.map fst fields) fields) ->
      let* row = Keeper_tool_call_view.row_of_json raw |> Result.map_error (fun _ -> Conflict) in
      let get key = List.assoc_opt key fields in
      if not (write_tool row.tool) then Error Conflict
      else
        let settled =
          match row.outcome, get "wire_outcome" with
          | Succeeded, Some (`String "ok") when Option.is_none row.failure_class -> Some true
          | Failed, Some (`String "error") -> Some false
          | (Succeeded | Failed | Deferred | Unsettled | Malformed), _ -> None
        in
        (match settled, get "output", row.truncated_to, row.stored_output with
         | Some succeeded, Some (`String output), None, None
           when Option.for_all (Int.equal (String.length output)) row.result_bytes ->
           let input = Option.value (get "input") ~default:`Null in
           Ok (Receipt.replacement ~succeeded ~input ~output)
         | _ -> Ok Receipt.Unconfirmed)
    | _ -> Error Conflict
;;

let optional f = function None -> `Null | Some value -> f value
let text s = `String s
let integer n = `Int n
let outcome value = text (Keeper_turn_log_codec.outcome_token value)

let journal_json history =
  let status name fields = `Assoc (("status", text name) :: fields) in
  match history with
  | History.Conflict -> status "conflict" []
  | Unavailable -> status "unavailable" []
  | Linked {beginning; evidence; matched_seq; through_seq; through_revision; moves; removed_at} ->
    let checkpoint =
      match beginning with Original_start -> `Null | Retained_checkpoint seq -> integer seq
    in
    let move (m : History.move) =
      let relation = match m.relation with Revision -> "revision" | Merge -> "merge" in
      `Assoc ["seq", integer m.seq; "relation", text relation; "target", text m.target]
    in
    status (match evidence with Direct -> "direct" | Compacted -> "compacted")
      [ "from_checkpoint", checkpoint
      ; "matched_seq", integer matched_seq
      ; "through_seq", integer through_seq
      ; "through_revision", integer through_revision
      ; "moves", `List (List.map move moves)
      ; "removed_at", optional integer removed_at ]
;;

let capture_json (r : Receipt.replacement) later index turn_ref =
  let status name = `Assoc ["status", text name] in
  match index with
  | Error _ -> status "unavailable"
  | Ok lookup ->
    match lookup turn_ref with
    | None -> status "missing"
    | Some { Capture.ie_ordinary_memory_ids = None; _ } -> status "unobserved"
    | Some { Capture.ie_ordinary_memory_ids = Some ids; _ } ->
      let contains id = List.mem id ids in
      let matches moves =
        `List (List.filter_map
          (fun (m : History.move) -> if contains m.target then Some (integer m.seq) else None)
          moves)
      in
      `Assoc [ "status", text "observed"
             ; "before", `Bool (contains r.before)
             ; "after", `Bool (contains r.after)
             ; "later", optional matches later ]
;;

let subsequent ~config ~keeper r history (page : Turns.page) =
  let refs = List.map (fun (t : Turns.turn) -> t.turn_ref) page.turns in
  let index = Capture.index_for_turns ~config ~keeper refs in
  let later = match history with
    | History.Linked h -> Some h.moves
    | Conflict | Unavailable -> None in
  let turn (t : Turns.turn) =
    `Assoc [ "turn_ref", text (Ids.Turn_ref.to_string t.turn_ref); "runtime", text t.runtime
           ; "distance", integer t.distance
           ; "outcome", optional outcome t.outcome
           ; "assembly", capture_json r later index t.turn_ref ]
  in
  let coverage, next =
    match page.coverage with
    | Complete -> "complete", None
    | More cursor -> "more", Some cursor
    | Reset -> "reset", None
    | Overlap -> "overlap", None
    | Missing -> "missing", None
    | Gap -> "gap", None
    | Ambiguous -> "ambiguous", None
  in
  `Assoc [ "coverage", text coverage; "next", optional text next
         ; "source_found", `Bool (Option.is_some page.generation)
         ; "source_outcome", optional outcome page.origin
         ; "turns", `List (List.map turn page.turns) ]
;;

let read ~config ~keeper ({turn_ref; execution_id; cursor} as request) =
  let store = Dated_jsonl.open_store (Dated_jsonl.Store.at
      (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls) in
  let* rows = Keeper_tool_call_index.by_execution_ids ~store ~keeper_name:keeper
      ~execution_ids:[execution_id] |> Result.map_error (fun _ -> Unavailable) in
  let* result = receipt ~keeper request rows in
  let answer name fields =
    Ok (`Assoc (["keeper", text keeper; "turn_ref", text (Ids.Turn_ref.to_string turn_ref);
                "execution_id", text execution_id; "cursor", optional text cursor; "outcome", text name]
               @ fields))
  in
  match result with
  | (Unconfirmed | Refused | Unchanged) when Option.is_some cursor -> Error Conflict
  | Unconfirmed -> answer "unconfirmed" []
  | Refused -> answer "refused" []
  | Unchanged -> answer "unchanged" []
  | Committed r ->
    let base_path = config.Workspace.base_path in
    let binding = Writers.binding ~base_path in
    let* page = Turns.read ~config ~keeper ~turn_ref ~execution_id ~cursor
                |> Result.map_error (fun Turns.Invalid_cursor -> Conflict) in
    let history = History.read ~keepers_dir:binding.keepers_dir ~keeper_id:keeper
                    ~turn_ref ~turn_log:page.generation r in
    let following = subsequent ~config ~keeper r history page in
    if not (Writers.current ~base_path binding) then Error Conflict
    else
      answer "committed"
        [ "before", text r.before; "after", text r.after; "revision", integer r.revision
        ; "disposition", text (Receipt.disposition_name r.disposition)
        ; "invalidated", integer (List.length r.invalidations)
        ; "summary_retained", optional (fun b -> `Bool b) r.summary_retained
        ; "journal", journal_json history; "subsequent", following ]
;;

let handle_get state req reqd keeper =
  let respond status json =
    Http.Response.bytes ~status
      ~headers:["cache-control", "no-store"; "referrer-policy", "no-referrer"]
      ~content_type:"application/json; charset=utf-8" (Yojson.Safe.to_string json) reqd
  in
  let error status reason = respond status (`Assoc ["error", text reason]) in
  let config = Mcp_server.workspace_config state in
  let result =
    if not (Keeper_config.validate_name keeper) then Error Bad_request
    else
      let* request = parse req in
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> read ~config ~keeper request)
  in
  match result with
  | Ok json -> respond `OK json
  | Error Bad_request -> error `Bad_request "invalid replacement coordinates"
  | Error Missing -> error `Not_found "write not retained"
  | Error Conflict -> error `Conflict "replacement coordinates unavailable or changed"
  | Error Unavailable -> error `Service_unavailable "write evidence unavailable"
;;
