module Resolution = Keeper_usage_resolution
module Window = Keeper_prompt_cache_window

(* A conversation opening is evidence inside an aligned counter boundary.
   It cannot be carried independently alongside an unverified boundary. *)
type basis =
  | Client_turn of
      { session : Runtime_observation.client_session option
      ; first : Window.counts option
      }
  | Conversation of
      { position : Resolution.cumulative_position
      ; session : Runtime_observation.client_session option
      ; boundary : Window.counter_boundary
      }
  | Request_series of { count : int; first : Window.counts }

type exclusions = { attempts : int; readings : int }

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
      ; exclusions : exclusions option
      }

(* A single resolved request is not a total over tool rounds. Only the
   writer, which saw every reading and the winning attempt, can give that
   total. The last request must fit in it even when a row is damaged. *)
let paired ~basis ~runtime_id ~client_session ~window (sample : Resolution.sample) =
  let measured basis counts =
    let exclusions =
      Option.map (fun (w : Window.t) ->
        { attempts = w.excluded_attempts; readings = w.excluded_readings }) window
    in
    Measured { basis; runtime_id; counts; exclusions }
  in
  let conversation owner position boundary total =
    if not (String.equal runtime_id owner) then Unreadable
    else
      match boundary with
      | Window.Aligned first when not (Window.contains total first) -> Unreadable
      | Aligned _ | Discontinuous | Unverified ->
        measured (Conversation { position; session = client_session; boundary }) total
  in
  let detail = Option.map (fun (w : Window.t) -> w.source) window in
  match basis, detail, Window.of_sample sample with
  | Resolution.Per_request, Some Window.Incomplete, _ -> Incomplete_series
  | _, _, None ->
    if Option.is_none sample.cache_read_input_tokens then Unreported else Unreadable
  | Per_request, Some (Requests { first; total; count }), Some last ->
    if Window.valid_series ~count ~first ~last ~total
    then measured (Request_series { count; first }) total
    else Unreadable
  | Per_request, None, _ | Unavailable, _, _ -> Unreported
  | Turn_total, None, Some total ->
    measured (Client_turn { session = client_session; first = None }) total
  | Turn_total, Some (Client first), Some total ->
    if Option.for_all (Window.contains total) first
    then measured (Client_turn { session = client_session; first }) total
    else Unreadable
  | Conversation_counter counter, Some (Counter boundary), Some total ->
    conversation counter.runtime_id counter.position boundary total
  | Conversation_counter counter, (None | Some (Client _)), Some total ->
    (* An older client receipt contains no counter at the opening. Fitting
       inside the session increase does not bind its candidate to this turn. *)
    conversation counter.runtime_id counter.position Window.Unverified total
  | Per_request, Some (Client _ | Counter _), _
  | Turn_total, Some (Counter _), _
  | (Turn_total | Conversation_counter _), Some (Requests _ | Incomplete), _ -> Unreadable
;;

(* Keep the counts even if the optional delivery is damaged. A runtime id
   is operator-defined. Only the producer identifies a client, and the
   usage scope alone cannot distinguish ACP from Claude Code or Codex. *)
let session_of_runtime ~basis (runtime : Yojson.Safe.t) =
  let fields = match runtime with `Assoc fields -> fields | _ -> [] in
  let sources = List.filter (fun (key, _) -> key = "attempt_details_source") fields in
  let decisions =
    List.filter (function
      | ("codex_start" | "codex_resume" | "claude_code_delivery" | "acp_delivery"), _ -> true
      | _ -> false) fields
  in
  let position_matches position =
    match basis with
    | Resolution.Turn_total -> true
    | Conversation_counter counter -> counter.position = position
    | Per_request | Unavailable -> false
  in
  let scope = Resolution.scope_of_basis basis in
  match sources, decisions with
  | [ _, `String "codex_app_server" ], [ "codex_start", `String start ]
    when scope = Runtime_usage_scope.Conversation_cumulative && position_matches Resolution.Fresh ->
    Option.map (fun reason -> Runtime_observation.Codex_start reason)
      (Runtime_observation.codex_start_of_string start)
  | [ _, `String "codex_app_server" ], [ "codex_resume", json ]
    when scope = Runtime_usage_scope.Conversation_cumulative && position_matches Resolution.Resumed ->
    Option.map (fun delivery -> Runtime_observation.Codex_resume delivery)
      (Result.to_option (Runtime_prompt_delivery.of_json json))
  | [ _, `String "claude_code" ], [ "claude_code_delivery", json ] when scope = Runtime_usage_scope.Turn_total ->
    Option.map (fun delivery -> Runtime_observation.Claude_code_session delivery)
      (Result.to_option (Runtime_prompt_delivery.claude_of_json json))
  | [ _, `String source ], [ "acp_delivery", json ] ->
    let driver_matches driver =
      String.equal source (Runtime_acp_driver.execution_label driver)
      && scope = Keeper_acp_usage.usage_scope_of_driver driver
    in
    if not (List.exists driver_matches Runtime_acp_driver.all_drivers) then None
    else
      (match Runtime_prompt_delivery.acp_of_json json with
       | Error _ -> None
       | Ok delivery ->
         let position = match delivery with
           | Acp_start -> Resolution.Fresh
           | Acp_resume _ -> Resolution.Resumed
         in
         if position_matches position then Some (Runtime_observation.Acp_session delivery)
         else None)
  | _ -> None
;;

let of_turn row =
  let module Usage = Keeper_metric_usage in
  let reading = Usage.read row in
  match reading.resolution with
  | Usage.Unreported -> Unreported
  | Unread -> Unreadable
  | Reported { delta = None; status; _ } ->
    (match status with
     | Usage_missing -> Unreported
     | Baseline_missing | Counter_regressed | Invalid_observation | Scope_unavailable ->
       Unresolved status
     | Exact | Exact_cost_unavailable -> Unreadable)
  | Reported { delta = Some sample; basis; _ } ->
    match reading.cache, Usage.values "runtime" row with
    | Unread, _ -> Unreadable
    | Unreported, _ when Option.is_some sample.cache_read_input_tokens -> Unreported
    | (Reported _ | Unreported), [] -> Unreported
    | (Reported _ | Unreported), [ (`Assoc _ as runtime) ] ->
      (match Usage.values "runtime_id" runtime with
       | [] | [ `Null ] -> Unreported
       | [ `String runtime_id ] when String.trim runtime_id <> "" ->
         let client_session = session_of_runtime ~basis runtime in
         let paired = paired ~basis ~runtime_id ~client_session in
         (match Usage.values "cache_window" row with
          | [] | [ `Null ] -> paired ~window:None sample
          | [ value ] ->
            (match Window.of_json value with
             | Ok window -> paired ~window:(Some window) sample
             | Error _ -> Unreadable)
          | _ :: _ :: _ -> Unreadable)
       | _ -> Unreadable)
    | (Reported _ | Unreported), _ -> Unreadable
;;

let cacheable = function
  | Retry_read -> false
  | Unreported | Unreadable | Unresolved _ | Incomplete_series | Measured _ -> true
;;

type page = (string * int, t) Hashtbl.t

let key_of_ref ref = Ids.Turn_ref.trace_id ref, Ids.Turn_ref.absolute_turn ref

let find page ref =
  Option.value (Hashtbl.find_opt page (key_of_ref ref)) ~default:Unreported
;;

let page_cacheable page = Hashtbl.to_seq_values page |> Seq.for_all cacheable

(* Only the named preparation can be settled by this row. The day file
   orders appends. Seeing a lower turn number does not settle a missing
   turn, and an ambiguous row cannot authorize either candidate. *)
let read_page ~store ~keeper captures =
  let now = Time_compat.now () in
  let page = Hashtbl.create (List.length captures) in
  let pending = Hashtbl.create (List.length captures) in
  let resolve key reading =
    Hashtbl.remove pending key;
    Hashtbl.replace page key reading
  in
  let since =
    List.fold_left
      (fun since (ref, at) ->
         let key = key_of_ref ref in
         if Hashtbl.mem page key
            || Option.exists (fun old -> not (Float.equal old at)) (Hashtbl.find_opt pending key)
         then (resolve key Unreadable; since)
         else if not (Float.is_finite at) || at < 0. || at > now then (
           resolve key (if at > now then Retry_read else Unreadable);
           since)
         else (
           Hashtbl.replace pending key at;
           Float.min since at))
      now captures
  in
  let gap = ref Unreported in
  let fields = ("name", `String keeper) :: Keeper_metrics_record.fields Turn in
  let record row =
    let values key = Keeper_metric_usage.values key row in
    let rec identify unique = function
      | [] -> Some unique
      | (key, expected) :: rest ->
        (match values key with
         | [ value ] when Yojson.Safe.equal value expected -> identify unique rest
         | candidates when List.exists (Yojson.Safe.equal expected) candidates ->
           identify false rest
         | _ -> None)
    in
    match identify true fields with
    | None -> ()
    | Some unique ->
      match values "trace_id", values "keeper_turn_id" with
      | [ `String trace ], [ `Int turn ] ->
        let key = trace, turn in
        Option.iter
          (fun captured_at ->
             let reading =
               match unique, values "ts_unix" with
               | true, [ `Float at ] when Float.is_finite at && at >= 0. ->
                 if at >= captured_at then of_turn row else Unreported
               | true, [ `Int at ] when at >= 0 ->
                 if float_of_int at >= captured_at then of_turn row else Unreported
               | _ -> Unreadable
             in
             resolve key reading)
          (Hashtbl.find_opt pending key)
      | [], _ | _, [] -> ()
      | traces, turns ->
        (* Do not pick the first duplicate, nor let a prior success for
           any claimed identity leak through a conflicting settlement. *)
        Hashtbl.filter_map_inplace
          (fun ((trace, turn) as key) at ->
             if List.mem (`String trace) traces && List.mem (`Int turn) turns then (
               Hashtbl.replace page key Unreadable;
               None)
             else Some at)
          pending
  in
  let select entry =
    (match entry with
     | Dated_jsonl.Malformed_json _ -> gap := Unreadable
     | Dated_jsonl.Parsed row -> record row);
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
  Hashtbl.iter (fun key _ -> Hashtbl.replace page key !gap) pending;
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
  | Measured { basis; runtime_id; counts; exclusions } ->
    let fields_of_session receipt =
      Option.to_list (Option.map Runtime_observation.client_session_field receipt)
    in
    let scope, first, fields =
      match basis with
      | Client_turn { session; first } -> "client_turn", first, fields_of_session session
      | Conversation { position; session; boundary } ->
        let first = match boundary with
          | Window.Aligned counts -> Some counts
          | Discontinuous | Unverified -> None
        in
        "conversation_delta", first,
        ("position", `String (Resolution.position_to_string position))
        :: ("turn_boundary", `String (Window.boundary_to_string boundary))
        :: fields_of_session session
      | Request_series { count; first } ->
        "request_series", Some first, [ "request_count", `Int count ]
    in
    let exclusions =
      match exclusions with
      | None -> []
      | Some { attempts; readings } ->
        [ "excluded_attempts", `Int attempts; "excluded_readings", `Int readings ]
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
    | Measured { basis = (Client_turn _ | Conversation _); _ }
    | Unreported | Unreadable | Retry_read | Unresolved _ -> "client_cache"
  in
  key, to_json value
;;
