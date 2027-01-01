open Json_decode_fields
module Requests = Map.Make (String)

type unheard =
  | No_server_fiber | Server_stopping | Patches_unread | Pass_raised
  | No_walk_took | Walk_refused | Unknown_cause

type reason =
  | Provider_unavailable of { limited : bool; authentication : bool; denied : bool }
  | Model_held of string option
  | Patch_held of string option
  | Not_connected
  | Disabled
  | No_slots
  | Registry_unavailable
  | Authentication_refused
  | Configuration_refused
  | In_progress
  | Awaiting_patch
  | Patch_unanswered
  | Patch_unheard of unheard
  | Patch_unreadable
  | Patch_refused

type t = reason option Requests.t
let empty = Requests.empty

let request_id item =
  match member "request_id" item with
  | `String id when String.trim id <> "" -> Some id
  | _ -> None

let until why =
  match Wire_common.required_finite_float why "until" with
  | Ok seconds when seconds > 0. -> Time_codec.rfc3339_of_unix_checked seconds |> Result.to_option
  | Ok _ | Error _ -> None

let unheard why =
  match member "cause" why with
  | `String "no_server_fiber" -> No_server_fiber
  | `String "server_stopping" -> Server_stopping
  | `String "patches_unread" -> Patches_unread
  | `String "pass_raised" -> Pass_raised
  | `String "no_walk_took" -> No_walk_took
  | `String "walk_refused" -> Walk_refused
  | _ -> Unknown_cause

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
  | `String "every_slot_held" -> Some (Model_held (until why))
  | `String "patch_walk_held" -> Some (Patch_held (until why))
  | `String "lane_unconfigured" -> Some Not_connected
  | `String "lane_off" -> Some Disabled
  | `String "no_admitted_slots" -> Some No_slots
  | `String "lane_registry_unavailable" -> Some Registry_unavailable
  | `String "provider_auth_refused" -> Some Authentication_refused
  | `String "provider_configuration_refused" -> Some Configuration_refused
  | `String "attempt_in_progress" -> Some In_progress
  | `String ("patch_walk_ringing" | "patch_walk_awaited") -> Some Awaiting_patch
  | `String "patch_walk_unanswered" -> Some Patch_unanswered
  | `String "patch_walk_unheard" -> Some (Patch_unheard (unheard why))
  | `String "patch_walk_unreadable" -> Some Patch_unreadable
  | `String "patch_walk_refused" -> Some Patch_refused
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
