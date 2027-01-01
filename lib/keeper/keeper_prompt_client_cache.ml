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

type capture_link = Exact_capture | Legacy_turn

type t =
  | Capture_unmatched
  | Unreported
  | Unreadable
  | Retry_read
  | Unresolved of Resolution.status
  | Incomplete_series
  | Measured of
      { link : capture_link
      ; basis : basis
      ; runtime_id : string
      ; counts : Window.counts
      ; exclusions : exclusions option
      }

(* A single resolved request is not a total over tool rounds. Only the
   writer, which saw every reading and the winning attempt, can give that
   total. The last request must fit in it even when a row is damaged. *)
let paired ~link ~basis ~observation ~runtime_id ~client_session ~window (sample : Resolution.sample) =
  let measured basis counts =
    let exclusions =
      Option.map (fun (w : Window.t) ->
        { attempts = w.excluded_attempts; readings = w.excluded_readings }) window
    in
    Measured { link; basis; runtime_id; counts; exclusions }
  in
  let conversation owner position boundary total =
    if not (String.equal runtime_id owner) then Unreadable
    else
      match boundary with
      | Window.Aligned first when not (Window.contains total first) -> Unreadable
      | Aligned _ | Discontinuous | Unverified ->
        (* Older counters could carry an opening even though writes
           were present on just one side. Keep the measured increase. *)
        let boundary = Window.check_counter_writes ~observation ~total boundary in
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

let of_turn ~link row =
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
  | Reported { delta = Some sample; basis; observation; _ } ->
    match reading.cache, Usage.values "runtime" row with
    | Unread, _ -> Unreadable
    | Unreported, _ when Option.is_some sample.cache_read_input_tokens -> Unreported
    | (Reported _ | Unreported), [] -> Unreported
    | (Reported _ | Unreported), [ (`Assoc _ as runtime) ] ->
      (match Usage.values "runtime_id" runtime with
       | [] | [ `Null ] -> Unreported
       | [ `String runtime_id ] when String.trim runtime_id <> "" ->
         let client_session = session_of_runtime ~basis runtime in
         let paired = paired ~link ~basis ~observation ~runtime_id ~client_session in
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
  | Capture_unmatched | Unreported | Unreadable | Unresolved _ | Incomplete_series | Measured _ -> true
;;

type page = (string * int, t) Hashtbl.t

type preparation =
  { turn_ref : Ids.Turn_ref.t
  ; captured_at : float
  ; capture_id : string
  }

let key_of_ref ref = Ids.Turn_ref.trace_id ref, Ids.Turn_ref.absolute_turn ref

let find page ref =
  Option.value (Hashtbl.find_opt page (key_of_ref ref)) ~default:Unreported
;;

let page_cacheable page = Hashtbl.to_seq_values page |> Seq.for_all cacheable

module Target = Map.Make (struct
    type t = string * int
    let compare (a, i) (b, j) =
      match String.compare a b with 0 -> Int.compare i j | order -> order
  end)
module Files = Map.Make (String)

(* Only an exact requested identity can settle a turn. The day file
   orders appends. A lower turn number says nothing about a missing row. *)
let project ~fields ~wanted ~emit row =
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
        (fun { captured_at; capture_id; _ } ->
           let at_time at =
             (* A retry can settle after an earlier capture even when its
                own capture failed. Only pre-receipt metrics use time to
                exclude settlements from before the displayed preparation. *)
             match values "prompt_capture_id" with
             | [ `String id ] when String.equal capture_id id
                                  && String_util.is_lowercase_sha256_hex id ->
               if Float.is_finite at && at >= 0. then of_turn ~link:Exact_capture row
               else Unreadable
             | [] ->
               if not (Float.is_finite at) || at < 0. then Unreadable
               else if at < captured_at then Unreported
               else of_turn ~link:Legacy_turn row
             | _ :: _ -> Capture_unmatched
           in
           let reading =
             match unique, values "ts_unix" with
             | true, [ `Float at ] -> at_time at
             | true, [ `Int at ] -> at_time (float_of_int at)
             | _ -> Unreadable
           in
           emit key reading)
        (Target.find_opt key wanted)
    | [], _ | _, [] -> ()
    | traces, turns ->
      (* A conflicting identity must not select the first field or
         expose an earlier success for one of its candidates. *)
      Target.iter
        (fun ((trace, turn) as key) _ ->
           if List.mem (`String trace) traces && List.mem (`Int turn) turns
           then emit key Unreadable)
        wanted
;;

(* A page reader belongs to one immutable selection of capture times.
   Keep only that selection's results, never the full metrics rows. A
   heartbeat or a late settlement extends each file's fold, and replacing
   a file discards that file's previous answers. *)
let read_file ~project path previous =
  let empty = Target.empty, false in
  let consume (rows, damaged) = function
    | Dated_jsonl.Malformed_json _ -> rows, true
    | Dated_jsonl.Parsed row ->
      let next = ref rows in
      project ~emit:(fun key reading -> next := Target.add key reading !next) row;
      !next, damaged
  in
  let read cursor init =
    Dated_jsonl.fold_selected_file_appended_entries_result path ~cursor ~init ~f:consume
  in
  let from_start () = read None empty in
  match previous with
  | None -> from_start ()
  | Some (init, cursor) ->
    match read (Some cursor) init with
    | Ok Dated_jsonl.Cursor_invalidated -> from_start ()
    | (Ok (Dated_jsonl.Appended _) | Error _) as result -> result
;;

let prepare_page ~store ~keeper captures =
  let fields = ("name", `String keeper) :: Keeper_metrics_record.fields Turn in
  let files = Atomic.make Files.empty in
  fun () ->
    let now = Time_compat.now () in
    let page = Hashtbl.create (List.length captures) in
    let wanted, since =
      List.fold_left
        (fun (wanted, since) ({ turn_ref; captured_at = at; capture_id } as selected) ->
           let key = key_of_ref turn_ref in
           let refuse reading =
             Hashtbl.replace page key reading;
             Target.remove key wanted, since
           in
           if Hashtbl.mem page key
              || Option.exists (fun old ->
                   not (Float.equal old.captured_at at && String.equal old.capture_id capture_id))
                   (Target.find_opt key wanted)
           then refuse Unreadable
           else if not (Float.is_finite at) || at < 0. then refuse Unreadable
           else if at > now then refuse Retry_read
           else Target.add key selected wanted, Float.min since at)
        (Target.empty, now) captures
    in
    let project = project ~fields ~wanted in
    let previous = Atomic.get files in
    let rec visit current damaged missing = function
      | [] -> Ok (current, damaged, missing)
      | _ when Target.is_empty missing -> Ok (current, damaged, missing)
      | path :: older ->
        match read_file ~project path (Files.find_opt path previous) with
        | Error _ | Ok Dated_jsonl.Cursor_invalidated -> Error (current, missing)
        | Ok (Dated_jsonl.Appended ((rows, bad), cursor)) ->
          let missing = Target.fold (fun key reading acc ->
            if Target.mem key acc then Hashtbl.replace page key reading;
            Target.remove key acc) rows missing in
          visit (Files.add path ((rows, bad), cursor) current) (damaged || bad) missing older
    in
    let fill missing reading =
      Target.iter (fun key _ -> Hashtbl.replace page key reading) missing in
    if not (Target.is_empty wanted) then (
      match Dated_jsonl.range_day_file_paths_result store
              ~since:(Jsonl_writer.day_key ~ts:since) ~until:(Jsonl_writer.day_key ~ts:now)
      with
      | Error _ -> fill wanted Retry_read
      | Ok paths ->
        let remember current =
          (* Never keep a fold that omitted a then-future preparation. *)
          if Target.cardinal wanted = List.length captures
          then ignore (Atomic.compare_and_set files previous current)
        in
        match visit Files.empty false wanted (List.rev paths) with
        | Error (current, missing) ->
          remember current;
          fill missing Retry_read
        | Ok (current, damaged, missing) ->
          remember current;
          fill missing (if damaged then Unreadable else Unreported));
    page
;;

let read_page ~store ~keeper captures = prepare_page ~store ~keeper captures ()
;;

(* A single detail normally has a recent settlement. Keep the short reverse
   walk for it, stopping on the first exact match, with the same projection. *)
let read ~store ~keeper ({ turn_ref; captured_at; _ } as selected) =
  let now = Time_compat.now () in
  if not (Float.is_finite captured_at) || captured_at < 0. then Unreadable
  else if captured_at > now then Retry_read
  else
    let fields = ("name", `String keeper) :: Keeper_metrics_record.fields Turn in
    let wanted = Target.singleton (key_of_ref turn_ref) selected in
    let gap = ref Unreported in
    let select = function
      | Dated_jsonl.Malformed_json _ -> gap := Unreadable; None
      | Dated_jsonl.Parsed row ->
        let answer = ref None in
        project ~fields ~wanted ~emit:(fun _ reading -> answer := Some reading) row;
        !answer
    in
    let rec visit = function
      | [] -> !gap
      | path :: older ->
        (match Dated_jsonl.find_latest_entry_in_file_result path select with
         | Ok (Some reading) -> reading
         | Ok None -> visit older
         | Error _ -> Retry_read)
    in
    match Dated_jsonl.range_day_file_paths_result store
            ~since:(Jsonl_writer.day_key ~ts:captured_at) ~until:(Jsonl_writer.day_key ~ts:now)
    with
    | Ok paths -> visit (List.rev paths)
    | Error _ -> Retry_read
;;

let to_json = function
  | Capture_unmatched -> `Assoc [ "state", `String "capture_unmatched" ]
  | Unreported -> `Assoc [ "state", `String "unreported" ]
  | Unreadable | Retry_read -> `Assoc [ "state", `String "unreadable" ]
  | Unresolved status ->
    `Assoc [ "state", `String "unresolved"; "reason", `String (Resolution.status_to_string status) ]
  | Incomplete_series ->
    `Assoc [ "state", `String "unresolved"; "reason", `String "incomplete_requests" ]
  | Measured { link; basis; runtime_id; counts; exclusions } ->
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
       ; "capture_link", `String (match link with Exact_capture -> "exact" | Legacy_turn -> "turn")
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
    | Capture_unmatched | Unreported | Unreadable | Retry_read | Unresolved _ -> "client_cache"
  in
  key, to_json value
;;
