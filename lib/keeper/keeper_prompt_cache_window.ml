module Spend = Keeper_turn_spend
module Usage = Keeper_usage_resolution
module Runtime = Runtime_observation

type counts = { input : int; read : int; write : int option }

let counts input read write =
  match read with
  | Some read
    when read >= 0 && read <= input
         && Option.for_all (fun w -> w >= 0 && w <= input - read) write ->
    Some { input; read; write }
  | None | Some _ -> None
;;

let of_sample (sample : Usage.sample) =
  counts sample.input_tokens sample.cache_read_input_tokens sample.cache_creation_input_tokens
;;

let contains total part =
  part.read <= total.read
  && part.input - part.read <= total.input - total.read
  && match total.write, part.write with
     | Some all, Some written ->
       written <= all && part.input - part.read - written <= total.input - total.read - all
     | Some _, None | None, _ -> true
;;

type source =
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

(* The first counter can repeat an old count or include several calls. It
   is not a request. Admit the accompanying measured request only if taking
   it off that frame lands on the resolved starting count for both fields. *)
let client_first (resolution : Usage.t) opening =
  let open Option.Syntax in
  let* delta = resolution.delta in
  let* total = of_sample delta in
  let* first =
    match resolution.basis, opening with
    | Usage.Turn_total, Some (Runtime.Client_request request) -> of_request request
    | Conversation_counter _, Some (Counter_request { first; next_distinct }) ->
      let* observed = resolution.observation in
      let* final = of_sample observed in
      let base_input = final.input - total.input and base_read = final.read - total.read in
      let* candidate =
        if first.at_input = base_input && first.at_read = base_read then (
          let* cursor = counts base_input (Some base_read) None in
          let* previous = of_request first.request in
          if contains cursor previous then next_distinct else None)
        else Some first
      in
      let* measured = of_request candidate.request in
      if candidate.at_input >= measured.input && candidate.at_read >= measured.read
         && candidate.at_input - measured.input = base_input
         && candidate.at_read - measured.read = base_read
      then Some measured else None
    | (Per_request | Unavailable), (None | Some (Client_request _ | Counter_request _))
    | Turn_total, (None | Some (Counter_request _))
    | Conversation_counter _, (None | Some (Client_request _)) -> None
  in
  if contains total first then Some first else None
;;

let add left right =
  if right.input > max_int - left.input then None
  else
    let write =
      match left.write, right.write with
      | Some a, Some b -> Some (a + b)
      | None, _ | _, None -> None
    in
    Some { input = left.input + right.input; read = left.read + right.read; write }
;;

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

let capture ~attempt_count ~(resolved : Spend.turn_resolution)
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
     | Turn_total | Conversation_counter _ ->
       let first = client_first winner.resolution runtime.opening_request in
       Some { source = Client first; excluded_attempts; excluded_readings = List.length earlier })
  | None, _ | Some _, _ -> None
;;

let counts_to_json c =
  `Assoc
    [ "input_tokens", `Int c.input
    ; "cache_read_input_tokens", `Int c.read
    ; "cache_creation_input_tokens", Json_encode.int_opt c.write
    ]
;;

let to_json t =
  let fields =
    match t.source with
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
