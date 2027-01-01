module Spend = Keeper_turn_spend
module Usage = Keeper_usage_resolution
module Runtime = Runtime_observation

type counts = Prompt_cache_counts.t

let counts input read write = Prompt_cache_counts.make ~input ~read ~write

let of_sample (sample : Usage.sample) =
  counts sample.input_tokens sample.cache_read_input_tokens sample.cache_creation_input_tokens
;;

let contains (total : counts) (part : counts) =
  part.read <= total.read
  && part.input - part.read <= total.input - total.read
  && match total.write, part.write with
     | Some all, Some written ->
       written <= all && part.input - part.read - written <= total.input - total.read - all
     | Some _, None | None, _ -> true
;;

type counter_boundary = Aligned of counts | Discontinuous | Unverified

let boundary_to_string = function
  | Aligned _ -> "aligned"
  | Discontinuous -> "discontinuous"
  | Unverified -> "unverified"
;;

type source =
  | Counter of counter_boundary
  | Client of counts option
  | Requests of { first : counts; total : counts; count : int }
  | Incomplete

type t =
  { source : source
  ; excluded_attempts : int
  ; excluded_readings : int
  }

let of_request (request : Runtime.request_context) =
  match request.provenance, request.cache with
  | Turn_input_provenance.Measured_request, Some cache when request.input_tokens > 0 ->
    counts request.input_tokens cache.cache_read_input_tokens cache.cache_creation_input_tokens
  | (Measured_request | Context_estimate | Agent_held_context), _ -> None
;;

let client_first (resolution : Usage.t) opening =
  let open Option.Syntax in
  let* delta = resolution.delta in
  let* total = of_sample delta in
  let* first = match opening with
    | Some (Runtime.Client_request request) -> of_request request
    | None | Some (Counter_request _) -> None
  in
  if contains total first then Some first else None
;;

let check_counter_writes ~(observation : Usage.sample option) ~(total : counts) boundary =
  match boundary with
  | Discontinuous | Unverified -> boundary
  | Aligned first ->
    match observation with
    | None -> Unverified
    | Some sample ->
      match sample.cache_creation_input_tokens, total.write, first.write with
      | None, None, None | Some _, Some _, Some _ -> boundary
      | _ -> Unverified
;;

let write_difference total part =
  match total, part with
  | Some total, Some part -> Some (total - part)
  | None, _ | Some _, None -> None
;;

(* The session increase is durable spend even when it crosses an
   interruption. Only the response that supplied the final counter can
   show where its own requests began. An echoed cursor is not a request. *)
let opening_boundary ~(base : counts) ~output ~(total : counts) ~outputs (first : Runtime.counter_request) next =
  (* Missing writes throughout are normal for a client that reports
     only cache reads. A partial counter cannot certify a request. *)
  let candidate (frame : Runtime.counter_request) =
    match of_request frame.request, frame.request.output_tokens with
    | Some measured, Some produced
      when produced >= 0 && produced <= outputs
           && frame.at_input - measured.input = base.input
           && frame.at_read - measured.read = base.read
           && frame.at_output - produced = output
           && contains total measured ->
      (match base.write, frame.at_write, measured.write with
       | None, None, None -> Aligned measured
       | Some before, Some at, Some written ->
         if at - written = before then Aligned measured else Discontinuous
       | _ -> Unverified)
    | Some _, Some _ -> Discontinuous
    | None, _ | _, None -> Unverified
  in
  if first.at_input = base.input && first.at_read = base.read then
    match of_request first.request, first.request.output_tokens, next with
    | Some previous, Some produced, Some frame
      when first.at_output = output && produced >= 0 && produced <= output
           && contains base previous ->
      (match base.write, first.at_write with
       | Some before, Some at -> if before = at then candidate frame else Discontinuous
       | None, None when Option.is_none previous.write -> candidate frame
       | None, _ | Some _, None -> Unverified)
    | Some _, Some _, Some _ -> Discontinuous
    | None, _, _ | _, None, _ | _, _, None -> Unverified
  else candidate first
;;

let counter_boundary ~starting_cursor (winner : Spend.resolved) opening =
  let open Option.Syntax in
  let r = winner.resolution in
  let evidence =
    let* observed = r.observation in
    let* delta = r.delta in
    let* final = of_sample observed in
    let* total = of_sample delta in
    let* base = counts (final.input - total.input) (Some (final.read - total.read))
        (write_difference final.write total.write) in
    let output = observed.output_tokens - delta.output_tokens in
    match r.basis, opening with
    | Usage.Conversation_counter counter,
      Some (Runtime.Counter_request { conversation_id; response_id; first; next_distinct; previous_checkpoint })
      when String.equal counter.runtime_id winner.runtime_id
           && String.equal counter.conversation_id conversation_id
           && String.equal winner.reading.response_id response_id
           && String.trim response_id <> "" && String.trim conversation_id <> ""
           && output >= 0 ->
      let boundary =
        opening_boundary ~base ~output ~total ~outputs:delta.output_tokens first next_distinct
        |> check_counter_writes ~observation:r.observation ~total
      in
      (* A single missing response, replayed under the current turn id,
         can reconcile arithmetically. On resume the prior settlement
         must independently certify the starting cursor. *)
      (match boundary, counter.position with
       | (Discontinuous | Unverified), (Fresh | Resumed) | Aligned _, Fresh -> Some boundary
       | Aligned _, Resumed ->
         let* checkpoint = previous_checkpoint in
         let* prior = Usage.confirmed_cursor starting_cursor
             ~runtime_id:counter.runtime_id ~conversation_id ~checkpoint in
         let* saved = of_sample prior.cumulative in
         if saved.input = base.input && saved.read = base.read
            && prior.cumulative.output_tokens = output
            && Option.equal Int.equal saved.write base.write
         then Some boundary else None)
    | (Conversation_counter _ | Per_request | Turn_total | Unavailable),
      (None | Some (Client_request _ | Counter_request _)) -> None
  in
  Option.value evidence ~default:Unverified
;;

let add = Prompt_cache_counts.add

let valid_series ~count ~first ~last ~total =
  if count = 1 then first = total && last = total
  else
    match add first last with
    | None -> false
    | Some ends ->
      first.input > 0 && last.input > 0
      && if count = 2 then ends = total
         else count > 2 && total.input - ends.input >= count - 2 && contains total ends
              && (Option.is_none total.write || Option.is_some ends.write)
;;

let requests ~runtime_id readings =
  let open Option.Syntax in
  let part (r : Spend.resolved) =
    match r.resolution.basis, r.resolution.delta with
    | Usage.Per_request, Some sample when String.equal r.runtime_id runtime_id ->
      let* part = of_sample sample in
      if part.input > 0 then Some part else None
    | (Per_request | Turn_total | Conversation_counter _ | Unavailable), _ -> None
  in
  match readings with
  | [] -> Incomplete
  | head :: rest ->
    let series =
      let* first = part head in
      let* total =
        List.fold_left
          (fun state r ->
             let* total = state in
             let* next = part r in
             add total next)
          (Some first) rest
      in
      Some (Requests { first; total; count = List.length readings })
    in
    Option.value series ~default:Incomplete
;;

let capture ~starting_cursor ~attempt_count ~(resolved : Spend.turn_resolution)
    ~(runtime : Runtime.runtime_observation option) =
  match resolved.turn_reading, runtime with
  | Some winner, Some runtime
    when attempt_count > 0 && String.equal winner.runtime_id runtime.runtime_id ->
    let same_attempt (r : Spend.resolved) =
      String.equal r.routing_run_id winner.routing_run_id
      && r.lane_attempt_index = winner.lane_attempt_index
    in
    let earlier = List.filter same_attempt resolved.other_readings in
    let excluded_attempts = attempt_count - 1 in
    (match winner.resolution.basis with
     | Usage.Unavailable -> None
     | Per_request ->
       let source = requests ~runtime_id:winner.runtime_id (earlier @ [ winner ]) in
       Some { source; excluded_attempts; excluded_readings = 0 }
     | Turn_total ->
       let source = Client (client_first winner.resolution runtime.opening_request) in
       Some { source; excluded_attempts; excluded_readings = List.length earlier }
     | Conversation_counter _ ->
       let source = Counter (counter_boundary ~starting_cursor winner runtime.opening_request) in
       Some { source; excluded_attempts; excluded_readings = List.length earlier })
  | None, _ | Some _, _ -> None
;;

let counts_to_json (c : counts) =
  `Assoc
    [ "input_tokens", `Int c.input
    ; "cache_read_input_tokens", `Int c.read
    ; "cache_creation_input_tokens", Json_encode.int_opt c.write
    ]
;;

let to_json t =
  let fields =
    match t.source with
    | Counter boundary ->
      let first = match boundary with
        | Aligned first -> counts_to_json first
        | Discontinuous | Unverified -> `Null
      in
      [ "kind", `String "counter"; "turn_boundary", `String (boundary_to_string boundary)
      ; "first", first ]
    | Client opening ->
      [ "kind", `String "client"
      ; "first", (match opening with None -> `Null | Some c -> counts_to_json c)
      ]
    | Requests { first; total; count } ->
      [ "kind", `String "requests"; "first", counts_to_json first
      ; "total", counts_to_json total; "count", `Int count ]
    | Incomplete -> [ "kind", `String "incomplete" ]
  in
  `Assoc (("excluded_attempts", `Int t.excluded_attempts)
          :: ("excluded_readings", `Int t.excluded_readings) :: fields)
;;

let count name json =
  match Json_util.assoc_member_opt name json with
  | Some (`Int n) when n >= 0 -> Ok n
  | _ -> Error ("invalid cache count " ^ name)
;;

let of_json json =
  let open Result.Syntax in
  let field name =
    match Json_util.assoc_member_opt name json with
    | Some value -> Ok value
    | None -> Error ("missing cache field " ^ name)
  in
  let decode value =
    let* _ = Json_decode_fields.object_fields ~context:"cache counts"
        ~required:[ "input_tokens"; "cache_read_input_tokens"; "cache_creation_input_tokens" ] value in
    let* input = count "input_tokens" value in
    let* read = count "cache_read_input_tokens" value in
    let* write =
      match Json_util.assoc_member_opt "cache_creation_input_tokens" value with
      | Some `Null -> Ok None
      | _ -> Result.map Option.some (count "cache_creation_input_tokens" value)
    in
    match counts input (Some read) write with
    | Some c when input > 0 -> Ok c
    | Some _ | None -> Error "inconsistent cache counts"
  in
  let* excluded_attempts = count "excluded_attempts" json in
  let* excluded_readings = count "excluded_readings" json in
  let shape extra =
    Json_decode_fields.object_fields ~context:"cache window"
      ~required:("kind" :: "excluded_attempts" :: "excluded_readings" :: extra) json
  in
  let* kind = field "kind" in
  let* source =
    match kind with
    | `String "counter" ->
      let* _ = shape [ "turn_boundary"; "first" ] in
      let* state = field "turn_boundary" in
      let* first = field "first" in
      (match state, first with
       | `String "aligned", value -> let+ c = decode value in Counter (Aligned c)
       | `String "discontinuous", `Null -> Ok (Counter Discontinuous)
       | `String "unverified", `Null -> Ok (Counter Unverified)
       | _ -> Error "inconsistent counter boundary")
    | `String "client" ->
      let* _ = shape [ "first" ] in
      let* first = field "first" in
      (match first with
       | `Null -> Ok (Client None)
       | value -> let+ c = decode value in Client (Some c))
    | `String "requests" when excluded_readings = 0 ->
      let* _ = shape [ "first"; "total"; "count" ] in
      let* first = Result.bind (field "first") decode in
      let* total = Result.bind (field "total") decode in
      let* count = count "count" json in
      if (count = 1 && first = total)
         || (count > 1 && count <= total.input && first.input < total.input && contains total first)
      then Ok (Requests { first; total; count })
      else Error "inconsistent request series"
    | `String "incomplete" when excluded_readings = 0 ->
      let+ _ = shape [] in Incomplete
    | _ -> Error "unknown cache window"
  in
  Ok { source; excluded_attempts; excluded_readings }
;;
