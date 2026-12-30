module Resolution = Keeper_usage_resolution
module Window = Keeper_prompt_cache_window

type basis =
  | Client_turn of Runtime_prompt_delivery.claude option
  | Fresh_conversation of Runtime_observation.codex_start option
  | Resumed_conversation of Runtime_prompt_delivery.t option
  | Request_series of int

type t =
  | Unreported
  | Unreadable
  | Retry_read
  | Unresolved of Resolution.status
  | Incomplete_series
  | Measured of
      { basis : basis
      ; runtime_id : string
      ; counts : Window.counts
      ; first : Window.counts option
      ; window : Window.t option
      }

(* A single resolved request is not a total over tool rounds. Only the
   writer, which saw every reading and the winning attempt, can give that
   total. The last request must fit in it even when a row is damaged. *)
let paired ~basis ~runtime_id ~client_session ~window (sample : Resolution.sample) =
  let measured basis counts first =
    Measured { basis; runtime_id; counts; first; window }
  in
  let detail = Option.map (fun (w : Window.t) -> w.source) window in
  match basis, detail, Window.of_sample sample with
  | Resolution.Per_request, Some Window.Incomplete, _ -> Incomplete_series
  | _, _, None ->
    if Option.is_none sample.cache_read_input_tokens then Unreported else Unreadable
  | Per_request, Some (Requests { first; total; count }), Some last ->
    if Window.valid_series ~count ~first ~last ~total
    then measured (Request_series count) total (Some first)
    else Unreadable
  | Per_request, None, _ | Unavailable, _, _ -> Unreported
  | (Turn_total | Conversation_counter _), (None | Some (Client _)), Some total
  | Conversation_counter _, Some (Counter _), Some total ->
    let first = match detail with
      | Some (Window.Client first) -> first
      | Some (Counter (Aligned first)) -> Some first
      | None | Some (Counter (Discontinuous | Unverified) | Requests _ | Incomplete) -> None
    in
    if not (Option.for_all (Window.contains total) first) then Unreadable
    else
      (match basis with
       | Turn_total ->
         let delivery =
           match client_session with
           | Some (Runtime_observation.Claude_code_session delivery) -> Some delivery
           | Some (Codex_start _ | Codex_resume _) | None -> None
         in
         measured (Client_turn delivery) total first
       | Conversation_counter counter when String.equal runtime_id counter.runtime_id ->
         let scope = match counter.position, client_session with
           | Fresh, Some (Runtime_observation.Codex_start reason) -> Fresh_conversation (Some reason)
           | Fresh, (Some (Codex_resume _ | Claude_code_session _) | None) -> Fresh_conversation None
           | Resumed, Some (Codex_resume delivery) -> Resumed_conversation (Some delivery)
           | Resumed, (Some (Codex_start _ | Claude_code_session _) | None) -> Resumed_conversation None
         in
         measured scope total first
       | Conversation_counter _ | Per_request | Unavailable -> Unreadable)
  | Per_request, Some (Client _ | Counter _), _
  | Turn_total, Some (Counter _), _
  | (Turn_total | Conversation_counter _), Some (Requests _ | Incomplete), _ -> Unreadable
;;

(* The runtime emits one decision at most. Ignore repeated, cross-client
   or malformed optional receipts without throwing away valid counts.
   Other clients also report a turn total, so the scope alone cannot
   identify a Claude Code attempt. *)
let session_of_runtime (runtime : Yojson.Safe.t) =
  let fields = match runtime with `Assoc fields -> fields | _ -> [] in
  let decisions =
    List.filter (function
      | ("codex_start" | "codex_resume" | "claude_code_delivery"), _ -> true
      | _ -> false) fields
  in
  match decisions with
  | [ "codex_start", `String start ] ->
    Option.map (fun reason -> Runtime_observation.Codex_start reason)
      (Runtime_observation.codex_start_of_string start)
  | [ "codex_resume", json ] ->
    Option.map (fun delivery -> Runtime_observation.Codex_resume delivery)
      (Result.to_option (Runtime_prompt_delivery.of_json json))
  | [ "claude_code_delivery", json ]
    when List.filter (fun (key, _) -> key = "attempt_details_source") fields
         = [ "attempt_details_source", `String "claude_code" ] ->
    Option.map (fun delivery -> Runtime_observation.Claude_code_session delivery)
      (Result.to_option (Runtime_prompt_delivery.claude_of_json json))
  | _ -> None
;;

let of_turn row =
  let runtime = Json_util.assoc_object_opt "runtime" row in
  let runtime_id = Option.bind runtime (Json_util.assoc_string_opt "runtime_id") in
  match Json_util.assoc_member_opt "usage_resolution" row with
  | None | Some `Null -> Unreported
  | Some json ->
    (match Resolution.of_json json with
     | Error _ -> Unreadable
     | Ok { delta = None; status; _ } ->
       (match status with
        | Usage_missing -> Unreported
        | Baseline_missing | Counter_regressed | Invalid_observation | Scope_unavailable ->
          Unresolved status
        | Exact | Exact_cost_unavailable -> Unreadable)
     | Ok { delta = Some sample; basis; _ } ->
       match runtime_id, Json_util.assoc_string_opt "usage_trust" row with
       | Some runtime_id, Some trust
         when String.equal trust (Keeper_usage_trust.to_string Usage_trusted) ->
         let client_session = Option.bind runtime session_of_runtime in
         let paired = paired ~basis ~runtime_id ~client_session in
         (match Json_util.assoc_member_opt "cache_window" row with
          | None | Some `Null -> paired ~window:None sample
          | Some value ->
            match Window.of_json value with
            | Ok window -> paired ~window:(Some window) sample
            | Error _ -> Unreadable)
       | None, _ | Some _, None -> Unreported
       | Some _, Some trust ->
         if String.equal trust (Keeper_usage_trust.to_string Usage_missing)
         then Unreported
         else Unreadable)
;;

let cacheable = function
  | Retry_read -> false
  | Unreported | Unreadable | Unresolved _ | Incomplete_series | Measured _ -> true
;;

module Turns = Map.Make (Int)

type page = (string * int, t) Hashtbl.t

let find page ref =
  let key = Ids.Turn_ref.trace_id ref, Ids.Turn_ref.absolute_turn ref in
  Option.value (Hashtbl.find_opt page key) ~default:Unreported
;;

let page_cacheable page = Hashtbl.to_seq_values page |> Seq.for_all cacheable

let read_page ~store ~keeper captures =
  let now = Time_compat.now () in
  let page = Hashtbl.create (List.length captures) in
  let pending = Hashtbl.create 1 in
  let since =
    List.fold_left
      (fun since (ref, at) ->
         let trace = Ids.Turn_ref.trace_id ref and turn = Ids.Turn_ref.absolute_turn ref in
         if not (Float.is_finite at) || at < 0. || at > now then (
           Hashtbl.replace page (trace, turn) (if at > now then Retry_read else Unreadable);
           since)
         else (
           let turns = Option.value (Hashtbl.find_opt pending trace) ~default:Turns.empty in
           Hashtbl.replace pending trace (Turns.add turn at turns);
           Float.min since at))
      now captures
  in
  let gap = ref Unreported in
  let record trace turn row =
    match Hashtbl.find_opt pending trace with
    | None -> ()
    | Some turns ->
      (* A Keeper runs one turn at a time. Only a turn row in this trace
         closes gaps above it. Heartbeats can have older wall times. *)
      let older, wanted, skipped = Turns.split turn turns in
      Turns.iter (fun n _ -> Hashtbl.replace page (trace, n) !gap) skipped;
      if Turns.is_empty older then Hashtbl.remove pending trace
      else Hashtbl.replace pending trace older;
      Option.iter
        (fun captured_at ->
           let reading =
             match Json_util.get_float row "ts_unix" with
             | Some at when Float.is_finite at && at >= captured_at -> of_turn row
             | Some at when Float.is_finite at -> Unreported
             | Some _ | None -> Unreadable
           in
           Hashtbl.replace page (trace, turn) reading)
        wanted
  in
  let select entry =
    (match entry with
     | Dated_jsonl.Malformed_json _ -> gap := Unreadable
     | Dated_jsonl.Parsed row ->
       match Keeper_metrics_record.kind_of_json row with
       | Some Turn when Json_util.assoc_string_opt "name" row = Some keeper ->
         (match Json_util.assoc_string_opt "trace_id" row,
                Json_util.assoc_int_opt "keeper_turn_id" row with
          | Some trace, Some turn -> record trace turn row
          | None, _ | _, None -> ())
       | Some (Turn | Heartbeat) | None -> ());
    if Hashtbl.length pending = 0 then Some () else None
  in
  let rec visit = function
    | [] -> ()
    | path :: older ->
      (match Dated_jsonl.find_latest_entry_in_file_result path select with
       | Ok (Some ()) -> ()
       | Ok None -> visit older
       | Error _ -> gap := Retry_read)
  in
  if Hashtbl.length pending > 0 then (
    match Dated_jsonl.range_day_file_paths_result store
            ~since:(Jsonl_writer.day_key ~ts:since) ~until:(Jsonl_writer.day_key ~ts:now)
    with
    | Ok paths -> visit (List.rev paths)
    | Error _ -> gap := Retry_read);
  Hashtbl.iter
    (fun trace turns -> Turns.iter (fun turn _ -> Hashtbl.replace page (trace, turn) !gap) turns)
    pending;
  page
;;

let read ~store ~keeper ~turn_ref ~captured_at =
  find (read_page ~store ~keeper [ turn_ref, captured_at ]) turn_ref
;;

let to_json = function
  | Unreported -> `Assoc [ "state", `String "unreported" ]
  | Unreadable | Retry_read -> `Assoc [ "state", `String "unreadable" ]
  | Unresolved status ->
    `Assoc [ "state", `String "unresolved"; "reason", `String (Resolution.status_to_string status) ]
  | Incomplete_series ->
    `Assoc [ "state", `String "unresolved"; "reason", `String "incomplete_requests" ]
  | Measured { basis; runtime_id; counts; first; window } ->
    let session position extra =
      let boundary = match window with
        | Some { source = Counter boundary; _ } -> boundary
        | Some { source = Client _ | Requests _ | Incomplete; _ } | None -> Window.Unverified
      in
      "conversation_delta",
      ("position", `String (Resolution.position_to_string position))
      :: ("turn_boundary", `String (Window.boundary_to_string boundary)) :: extra
    in
    let scope, fields =
      match basis with
      | Client_turn None -> "client_turn", []
      | Client_turn (Some delivery) ->
        "client_turn", [ Runtime_observation.client_session_field (Claude_code_session delivery) ]
      | Fresh_conversation None -> session Fresh []
      | Fresh_conversation (Some reason) ->
        session Fresh [ Runtime_observation.client_session_field (Codex_start reason) ]
      | Resumed_conversation None -> session Resumed []
      | Resumed_conversation (Some delivery) ->
        session Resumed [ Runtime_observation.client_session_field (Codex_resume delivery) ]
      | Request_series count -> "request_series", [ "request_count", `Int count ]
    in
    let exclusions =
      match window with
      | None -> []
      | Some w ->
        [ "excluded_attempts", `Int w.excluded_attempts
        ; "excluded_readings", `Int w.excluded_readings ]
    in
    `Assoc
      ([ "state", `String "measured"
       ; "scope", `String scope
       ; "runtime_id", `String runtime_id
       ; "input_tokens", `Int counts.input
       ; "cache_read_input_tokens", `Int counts.read
       ; "cache_creation_input_tokens", Json_encode.int_opt counts.write
       ; "first_request", (match first with None -> `Null | Some c -> Window.counts_to_json c)
       ] @ fields @ exclusions)
;;

let response_field value =
  let key =
    match value with
    | Measured { basis = Request_series _; _ } | Incomplete_series -> "request_cache"
    | Measured { basis = (Client_turn _ | Fresh_conversation _ | Resumed_conversation _); _ }
    | Unreported | Unreadable | Retry_read | Unresolved _ -> "client_cache"
  in
  key, to_json value
;;
