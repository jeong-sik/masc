module Resolution = Keeper_usage_resolution

type basis = Client_turn | Conversation_delta

type t =
  | Unreported
  | Unreadable
  | Unresolved of Resolution.status
  | Measured of
      { basis : basis
      ; runtime_id : string
      ; input : int
      ; read : int
      }

let paired ~basis ~runtime_id (sample : Resolution.sample) =
  let input = sample.input_tokens in
  match sample.cache_read_input_tokens with
  | None -> Unreported
  | Some read ->
    if read > input
       || Option.exists (fun write -> write > input - read) sample.cache_creation_input_tokens
    then Unreadable
    else Measured { basis; runtime_id; input; read }
;;

(* Use the writer's resolved reading. A raw conversation counter and the
   newest request are both different measurements. A per-request resolution
   gives no additional client aggregate. *)
let of_turn row =
  let runtime_id =
    Option.bind (Json_util.assoc_object_opt "runtime" row)
      (Json_util.assoc_string_opt "runtime_id")
  in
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
         (match basis with
          | Turn_total -> paired ~basis:Client_turn ~runtime_id sample
          | Conversation_counter counter when String.equal runtime_id counter.runtime_id ->
            paired ~basis:Conversation_delta ~runtime_id sample
          | Conversation_counter _ -> Unreadable
          | Per_request | Unavailable -> Unreported)
       | None, _ | Some _, None -> Unreported
       | Some _, Some trust ->
         if String.equal trust (Keeper_usage_trust.to_string Usage_missing)
         then Unreported
         else Unreadable)
;;

let read ~store ~keeper ~turn_ref ~captured_at =
  let trace = Ids.Turn_ref.trace_id turn_ref in
  let turn = Ids.Turn_ref.absolute_turn turn_ref in
  (* A damaged line may hide the requested reading. Continue looking for
     an attributable row, but do not cache a gap as a missing report. *)
  let gap = ref Unreported in
  let select = function
    | Dated_jsonl.Malformed_json _ ->
      gap := Unreadable;
      None
    | Dated_jsonl.Parsed row ->
      match Keeper_metrics_record.kind_of_json row with
      | Some Turn when Json_util.assoc_string_opt "name" row = Some keeper
                       && Json_util.assoc_string_opt "trace_id" row = Some trace ->
        (match Json_util.assoc_int_opt "keeper_turn_id" row with
         | Some n when n = turn -> Some (of_turn row)
         | Some n when n < turn -> Some !gap
         | Some _ | None -> None)
      | Some (Turn | Heartbeat) | None -> None
  in
  (* A new trace need not have any settled turns. Bound even that search
     by the capture day. A heartbeat's timestamp may predate its append,
     so it cannot be used as a stopping point within those files. *)
  let rec visit = function
    | [] -> !gap
    | path :: older ->
      (match Dated_jsonl.find_latest_entry_in_file_result path select with
       | Ok (Some reading) -> reading
       | Ok None -> visit older
       | Error _ -> Unreadable)
  in
  let now = Time_compat.now () in
  if captured_at > now then Unreadable
  else
    match
      Dated_jsonl.range_day_file_paths_result store
        ~since:(Jsonl_writer.day_key ~ts:captured_at)
        ~until:(Jsonl_writer.day_key ~ts:now)
    with
    | Ok paths -> visit (List.rev paths)
    | Error _ -> Unreadable
;;

let readable = function
  | Unreadable -> false
  | Unreported | Unresolved _ | Measured _ -> true
;;

let to_json = function
  | Unreported -> `Assoc [ "state", `String "unreported" ]
  | Unreadable -> `Assoc [ "state", `String "unreadable" ]
  | Unresolved status ->
    `Assoc [ "state", `String "unresolved"; "reason", `String (Resolution.status_to_string status) ]
  | Measured { basis; runtime_id; input; read } ->
    let scope = match basis with
      | Client_turn -> "client_turn"
      | Conversation_delta -> "conversation_delta"
    in
    `Assoc
      [ "state", `String "measured"
      ; "scope", `String scope
      ; "runtime_id", `String runtime_id
      ; "input_tokens", `Int input
      ; "cache_read_input_tokens", `Int read
      ]
;;
