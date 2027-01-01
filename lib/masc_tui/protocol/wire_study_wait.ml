open Json_decode_fields
module Requests = Map.Make (String)

type reason =
  | Provider_unavailable of { limited : bool; authentication : bool; denied : bool }
  | Held_until of string
  | Not_connected
  | Disabled
  | No_slots
  | Authentication_refused
  | Configuration_refused
  | In_progress
  | Awaiting_patch

type t = reason option Requests.t
let empty = Requests.empty

let request_id item =
  match member "request_id" item with
  | `String id when String.trim id <> "" -> Some id
  | _ -> None

let reason ~prefix ~outputs wait =
  let why = member "reason" wait in
  match member "reason" why with
  | `String "provider_unavailable" ->
      (* A detail may quote a private answer or another request's status.
         Trust only typed flags on a model owned by this installation. *)
      let model = member "model" wait in
      let owned = match member "job" model with
        | `String job when String.starts_with ~prefix job ->
            let name = String.sub job (String.length prefix) (String.length job - String.length prefix) in
            String.trim name <> "" && not (String.contains name '/') &&
              (match member name outputs with `Assoc _ -> true | _ -> false)
        | _ -> false in
      let saw flag = owned && member flag model = `Bool true in
      Some (Provider_unavailable { limited = saw "http_429_observed";
        authentication = saw "http_401_observed"; denied = saw "http_403_observed" })
  | `String ("every_slot_held" | "patch_walk_held") ->
      (match Wire_common.required_finite_float why "until" with
       | Ok seconds when seconds > 0. ->
           Time_codec.rfc3339_of_unix_checked seconds |> Result.to_option |> Option.map (fun at -> Held_until at)
       | Ok _ | Error _ -> None)
  | `String "lane_unconfigured" -> Some Not_connected
  | `String "lane_off" -> Some Disabled
  | `String "no_admitted_slots" -> Some No_slots
  | `String "provider_auth_refused" -> Some Authentication_refused
  | `String "provider_configuration_refused" -> Some Configuration_refused
  | `String "attempt_in_progress" -> Some In_progress
  | `String ("patch_walk_ringing" | "patch_walk_awaited" | "patch_walk_unanswered") -> Some Awaiting_patch
  | _ -> None

let snapshot ~declaration_id instance =
  let host = member "host_requests" instance in
  let phase = member "kind" (member "phase" instance) in
  let known json key = Result.is_ok (Wire_common.required_nonblank_string json key) in
  if not (known instance "incarnation" && known (member "configuration" instance) "revision"
          && (phase = `String "attached" || phase = `String "observing")
          && member "waiting_complete" host = `Bool true && member "issue" host = `Null)
  then empty
  else
    let prefix = declaration_id ^ "/" and outputs = member "exact_outputs" (member "package" instance) in
    let add pending wait = match request_id wait with
      | None -> pending
      | Some id ->
          let value = if Requests.mem id pending then None else reason ~prefix ~outputs wait in
          Requests.add id value pending in
    match member "waiting" host with
    | `List entries -> List.fold_left add empty entries
    | _ -> empty

let for_questions waits ~lane rows =
  let add found row =
    if member "lane_id" row <> `String lane then found
    else
      let grade = member "grading" (member "fields" row) in
      match request_id grade with
      | Some id ->
          (match Requests.find_opt id waits with
           | None -> found
           | Some value -> Requests.add id (if Requests.mem id found then None else value) found)
      | None -> found in
  if Requests.is_empty waits then empty else List.fold_left add empty rows

let find waits grade =
  Option.bind (request_id grade) (fun id -> Option.join (Requests.find_opt id waits))
