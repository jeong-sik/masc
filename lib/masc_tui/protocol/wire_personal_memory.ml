open Masc_tui_core
module Fields = Json_decode_fields
open Result.Syntax

type fact = {
  memory_id : string;
  account_id : string;
  account_name : string option;
  guild_id : string option;
  channel_id : string;
  server_name : string option;
  channel_name : string option;
  claim : string;
  first_seen : float;
  last_seen : float;
  evidence_message_ids : string list;
}

type inventory =
  | No_snapshot
  | Snapshot of { revision : int; facts : fact list }

type refusal =
  | Not_authenticated
  | Not_permitted
  | Rate_limited

type read_failure =
  | Refused of refusal
  | Http_status of int
  | Unreachable of Health.transport_error
  | Unreadable_answer of string

type reason = string

type retraction_request = {
  keeper : string;
  plan_id : string;
  memory_id : string;
  reason : reason;
}

type support_invalidation = {
  invalidated_memory_id : string;
  missing_premise_ids : string list;
}

type retracted = {
  revision : int;
  removed_memory_ids : string list;
  support_invalidations : support_invalidation list;
}

type not_taken =
  | Keeper_not_registered
  | No_writer_in_process

type unconfirmed =
  | No_answer of Health.transport_error
  | Unexpected_status of int
  | Unreadable_receipt of string
  | Unsettled_write of string

type recovery =
  | Snapshot_pending of { commit_seq : int; revision : int }
  | Append_unconfirmed

type retraction_outcome =
  | Recovery_required of recovery
  | Retracted of retracted
  | Not_current
  | Rejected of int
  | Not_taken of not_taken
  | Unconfirmed of unconfirmed

let keeper_path ~keeper suffix =
  "/api/v1/keepers/" ^ Wire_common.percent_encode keeper ^ suffix

let path ~keeper = keeper_path ~keeper "/memory/personal"
let retraction_path ~keeper = keeper_path ~keeper "/memory/retractions"

(* ---------- Shared field readers ---------- *)

let text json key =
  let* value = Fields.required_string_field json key in
  if String.equal value "" then Error (key ^ " must not be empty")
  else Ok value

let instant json key =
  let* value = Fields.required_member json key in
  match value with
  | `Float value when Float.is_finite value -> Ok value
  | `Int value -> Ok (Float.of_int value)
  | `Float _ | `Null | `Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _ ->
      Error (key ^ " must be a finite number")

(* A closed discriminator: the one value this client reads, or an error. *)
let exactly json key expected =
  let* value = Fields.required_string_field json key in
  if String.equal value expected then Ok ()
  else Error (key ^ " is not " ^ expected)

let id_list json key =
  let* items = Fields.required_list_field json key in
  Fields.decode_list key
    (function
      | `String id when not (String.equal id "") -> Ok id
      | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _
      | `Assoc _ ->
          Error "must be a non-empty string")
    items

let echoes json key expected =
  let* value = Fields.required_string_field json key in
  if String.equal value expected then Ok ()
  else Error (key ^ " does not match the request")

(* ---------- The read ---------- *)

let account_id_of_json json =
  let* _ =
    Fields.object_fields ~context:"account"
      ~required:[ "kind"; "version"; "user_id" ] json
  in
  let* () = exactly json "kind" "discord_user" in
  let* version = Fields.required_int_field json "version" in
  if version <> 1 then Error "account version is not 1"
  else text json "user_id"

let destination_of_json json =
  let* _ =
    Fields.object_fields ~context:"conversation"
      ~required:[ "kind"; "guild_id"; "channel_id" ] json
  in
  let* () = exactly json "kind" "discord" in
  let* guild_id = Fields.required_nullable_string_field json "guild_id" in
  let* channel_id = text json "channel_id" in
  Ok (guild_id, channel_id)

let fact_of_json json =
  let* _ =
    Fields.object_fields ~context:"personal fact"
      ~required:[ "memory_id"; "account"; "account_name"; "conversation"; "server_name"
      ; "channel_name"; "claim"; "first_seen"; "last_seen"
      ; "evidence_message_ids" ]
      json
  in
  let* memory_id = text json "memory_id" in
  let* account = Fields.required_member json "account" in
  let* account_id = account_id_of_json account in
  let* account_name = Fields.required_nullable_string_field json "account_name" in
  let* conversation = Fields.required_member json "conversation" in
  let* guild_id, channel_id = destination_of_json conversation in
  let* server_name = Fields.required_nullable_string_field json "server_name" in
  let* channel_name = Fields.required_nullable_string_field json "channel_name" in
  let* claim = Fields.required_string_field json "claim" in
  let* first_seen = instant json "first_seen" in
  let* last_seen = instant json "last_seen" in
  let* evidence_message_ids = id_list json "evidence_message_ids" in
  if evidence_message_ids = [] then
    Error "evidence_message_ids must not be empty"
  else
    Ok
      { memory_id; account_id; account_name; guild_id; channel_id; server_name
      ; channel_name; claim; first_seen; last_seen; evidence_message_ids }

let repeats_a_memory_id (facts : fact list) =
  let ids = List.map (fun (fact : fact) -> fact.memory_id) facts in
  List.length (List.sort_uniq String.compare ids) <> List.length ids

let decode_inventory ~keeper json =
  let* present = Fields.required_bool_field json "present" in
  if not present then
    let* _ =
      Fields.object_fields ~context:"personal memory answer"
        ~required:[ "keeper"; "present" ] json
    in
    let* () = echoes json "keeper" keeper in
    Ok No_snapshot
  else
    let* _ =
      Fields.object_fields ~context:"personal memory answer"
        ~required:[ "keeper"; "present"; "revision"; "facts" ] json
    in
    let* () = echoes json "keeper" keeper in
    let* revision = Fields.required_nonnegative_int_field json "revision" in
    let* rows = Fields.required_list_field json "facts" in
    let* facts = Fields.decode_list "facts" fact_of_json rows in
    if repeats_a_memory_id facts then Error "facts repeat a memory_id"
    else Ok (Snapshot { revision; facts })

(* Yojson's parse error quotes the input, so it is replaced rather than
   carried. *)
let parse body =
  match Yojson.Safe.from_string body with
  | json -> Ok json
  | exception Yojson.Json_error _ -> Error "the answer is not JSON"

let read_of_response ~keeper ~status ~body =
  match status with
  | 200 ->
      Result.map_error
        (fun message -> Unreadable_answer message)
        (let* json = parse body in
         decode_inventory ~keeper json)
  | 401 -> Error (Refused Not_authenticated)
  | 403 -> Error (Refused Not_permitted)
  | 429 -> Error (Refused Rate_limited)
  | other -> Error (Http_status other)

(* ---------- The retraction ---------- *)

let reason_of_input input =
  match String.trim input with
  | "" -> None
  | trimmed -> Some trimmed

let retraction_body { keeper = _; plan_id; memory_id; reason } =
  `Assoc
    [ ("plan_id", `String plan_id)
    ; ( "retractions"
      , `List
          [ `Assoc
              [ ("memory_id", `String memory_id); ("reason", `String reason) ]
          ] )
    ]

let distinct_ids ids =
  let sorted = List.sort_uniq String.compare ids in
  if List.compare_lengths sorted ids = 0
     && List.for_all (fun id -> String.equal id (String.trim id)) ids
  then Ok sorted
  else Error "invalid or repeated memory id in the retraction receipt"

let invalidation_of_json json =
  let* _ =
    Fields.object_fields ~context:"support invalidation"
      ~required:[ "memory_id"; "missing_premise_ids" ] json
  in
  let* invalidated_memory_id = text json "memory_id" in
  let* missing_premise_ids = id_list json "missing_premise_ids" in
  let* _ = distinct_ids missing_premise_ids in
  if List.is_empty missing_premise_ids then Error "missing premise list is empty"
  else Ok { invalidated_memory_id; missing_premise_ids }

let row_outcome ~(request : retraction_request) json =
  let* outcome = Fields.required_string_field json "outcome" in
  match outcome with
  | "not_current" ->
      let* _ =
        Fields.object_fields ~context:"retraction row"
          ~required:[ "memory_id"; "outcome" ] json
      in
      let* () = echoes json "memory_id" request.memory_id in
      Ok Not_current
  | "retracted" ->
      let* fields =
        Fields.object_fields ~context:"retraction row"
          ~required:[ "memory_id"; "outcome"; "revision"; "removed_memory_ids"
          ; "support_invalidations" ]
          ~optional:[ "working_state_retained" ] json
      in
      (* Ordinary rows on this endpoint also describe a separate working
         summary. It has no place in the personal-memory view. *)
      let* () =
        if List.mem_assoc "working_state_retained" fields then
          let* (_ : bool) = Fields.required_bool_field json "working_state_retained" in
          Ok ()
        else Ok ()
      in
      let* () = echoes json "memory_id" request.memory_id in
      let* revision = Fields.required_nonnegative_int_field json "revision" in
      let* removed_memory_ids = id_list json "removed_memory_ids" in
      let* rows = Fields.required_list_field json "support_invalidations" in
      let* support_invalidations =
        Fields.decode_list "support_invalidations" invalidation_of_json rows
      in
      (* A direct retraction removes one fact. Other removals in this
         commit are exactly the facts that lost support. Missing premises
         can include earlier losses as well as this one. *)
      let invalidated = List.map (fun row -> row.invalidated_memory_id) support_invalidations in
      let* expected = distinct_ids (request.memory_id :: invalidated) in
      let* actual = distinct_ids removed_memory_ids in
      if revision = 0 || not (List.equal String.equal expected actual)
      then Error "retraction does not account for the removed memories"
      else Ok (Retracted { revision; removed_memory_ids; support_invalidations })
  | _unknown -> Error "retraction row outcome is not one this client reads"

let echoes_request ~(request : retraction_request) json =
  let* () = echoes json "keeper" request.keeper in
  echoes json "plan_id" request.plan_id

let ok_flag json expected =
  let* ok = Fields.required_bool_field json "ok" in
  if Bool.equal ok expected then Ok ()
  else Error "ok does not match the status"

let receipt_of_json ~request json =
  let* _ =
    Fields.object_fields ~context:"retraction receipt"
      ~required:[ "ok"; "keeper"; "plan_id"; "retractions" ] json
  in
  let* () = ok_flag json true in
  let* () = echoes_request ~request json in
  let* rows = Fields.required_list_field json "retractions" in
  match rows with
  | [ row ] -> row_outcome ~request row
  | [] | _ :: _ :: _ -> Error "the receipt does not hold exactly one row"

(* One fact was sent, so a writer that stopped at it answered none
   before it. Only the two matching recovery receipts have more fields.
   Prose is never interpreted as evidence. *)
let unwritable_of_json ~request ~status json =
  let* code = text json "unwritable" in
  let base =
    [ "ok"; "code"; "unwritable"; "keeper"; "plan_id"
    ; "stopped_at_memory_id"; "retractions" ]
  in
  let exact extra =
    let* _ =
      Fields.object_fields ~context:"unwritable answer" ~required:(base @ extra) json
    in
    Ok ()
  in
  let recovery disposition extra =
    let* () = exact ("effect_disposition" :: "what_committed" :: extra) in
    let* () = exactly json "effect_disposition" disposition in
    let* _ = text json "what_committed" in
    if status = 503 then Ok () else Error "unexpected recovery status"
  in
  let* () = ok_flag json false in
  let* () = exactly json "code" "memory_unwritable" in
  let* () = echoes_request ~request json in
  let* () = echoes json "stopped_at_memory_id" request.memory_id in
  let* rows = Fields.required_list_field json "retractions" in
  match rows with
  | _ :: _ -> Error "the writer answered a row before the one it stopped at"
  | [] ->
      match code with
      | "snapshot_pending" ->
          let* () = recovery "proven_post_effect" [ "commit_seq"; "revision" ] in
          let* commit_seq = Fields.required_nonnegative_int_field json "commit_seq" in
          let* revision = Fields.required_nonnegative_int_field json "revision" in
          if commit_seq = 0 || revision = 0 then Error "invalid commit identity"
          else Ok (Recovery_required (Snapshot_pending { commit_seq; revision }))
      | "append_unconfirmed" ->
          let* () = recovery "effect_outcome_unknown" [] in
          Ok (Recovery_required Append_unconfirmed)
      | other ->
          let* () = exact [] in
          (* Legacy stopped-writer codes could follow an append. *)
          Ok (match other with
              | "keeper_not_registered" -> Not_taken Keeper_not_registered
              | "no_writer_in_process" -> Not_taken No_writer_in_process
              | _ -> Unconfirmed (Unsettled_write other))

let retraction_of_response request ~status ~body =
  let read decode =
    let* json = parse body in
    decode ~request json
  in
  match status with
  | 200 -> (
      match read receipt_of_json with
      | Ok outcome -> outcome
      | Error message -> Unconfirmed (Unreadable_receipt message))
  | (400 | 401 | 403 | 404 | 409 | 413 | 429) as rejected -> Rejected rejected
  | other -> (
      match read (unwritable_of_json ~status) with
      | Ok outcome -> outcome
      | Error _not_an_unwritable_answer -> Unconfirmed (Unexpected_status other))
