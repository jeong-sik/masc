open Result.Syntax
open Json_decode_fields
open Wire_common

type delivery =
  | Preserve_only
  | Keeper_accepted of string
  | Keeper_deferred of string
  | Broadcast_committed
  | Delivery_failed
  | Delivery_pending_commit
  | Delivery_outcome_unknown
  | Delivery_unconfirmed

type receipt =
  | Attached of string
  | Observation_requested of string
  | Resources_retained of string
  | Already_released of string
  | Evidence_stored of { count : int; delivery : delivery }

let require test reason = if test then Ok () else Error reason

let check json =
  let positive key = not (has_field json key) || required_bool_field json key = Ok true in
  require (positive "ok" && positive "success" && not (has_field json "error" || has_field json "error_code"))
    "Contradictory Add-on response"

let expect json key expected =
  let* value = required_string_field json key in
  require (String.equal value expected && not (String.equal (String.trim expected) ""))
    ("Unexpected Add-on " ^ key)

let instance json =
  let* () = check json in
  let* id = required_nonblank_string json "instance_id" in
  let* () = expect json "incarnation" id in
  let* phase = required_object_field json "phase" in
  let* kind = required_nonblank_string phase "kind" in
  let* lifecycle = required_object_field json "lifecycle" in
  let* () = check phase in
  let* () = check lifecycle in
  let* () = expect lifecycle "kind" kind in
  Ok (id, kind, lifecycle)

let decode_attach ~manifest_path ~expected_execution_revision ~run_id ~binding json =
  let* id, kind, _ = instance json in
  let* () = require (kind = "attached" || kind = "observing") "Add-on is not attached" in
  let* () = expect json "manifest_path" (String.trim manifest_path) in
  let* () = expect json "run_id" (String.trim run_id) in
  let* revision = required_string_field json "execution_revision" in
  let* () = require (is_lowercase_sha256_hex revision &&
      Option.fold ~none:true ~some:(String.equal revision) expected_execution_revision)
      "Add-on package changed" in
  let* actual = required_object_field json "binding" in
  let* () = require (Yojson.Safe.equal actual binding) "Unexpected Add-on binding" in
  Ok (Attached id)

let decode_observe ~instance_id json =
  let* id, kind, _ = instance json in
  let* () = expect json "instance_id" (String.trim instance_id) in
  (* A wake can be coalesced, or even consumed by the time this snapshot
     arrives. It does not prove the worker completed an observation. *)
  let* () = require (List.mem kind [ "attached"; "observing"; "failed" ])
      "Unexpected worker state" in
  let* _ = required_nonnegative_int_field json "observation_seq" in
  let* _ = required_bool_field json "observation_pending" in
  Ok (Observation_requested id)

type release = Never_created | Container_released | Native_released | Native_retained

let cleanup ~instance_id json =
  let* id, kind, lifecycle = instance json in
  let* () = expect json "instance_id" (String.trim instance_id) in
  let* () = require (kind = "detached") "Cleanup not confirmed" in
  let* release = required_object_field lifecycle "release" in
  let* () = check release in
  let* release_kind = required_string_field release "kind" in
  let+ outcome = match release_kind with
    | "native_retained" | "native_released" ->
        let* () = expect release "instance_id" id in
        let+ _ = required_nonblank_string release "installation_id" in
        if String.equal release_kind "native_retained" then Native_retained else Native_released
    | "never_created" -> Ok Never_created
    | "released" ->
        let* engine = required_object_field release "engine" in
        let* () = check engine in
        let* engine_kind = required_string_field engine "kind" in
        let* _ = match engine_kind with
          | "docker" -> required_nonblank_string engine "id"
          | "apple_container" -> required_nonblank_string engine "app_root"
          | _ -> Error "Unknown Add-on engine" in
        let* container = required_nullable_string_field release "container_id" in
        let+ () = require (Option.fold ~none:true ~some:(fun s -> String.trim s <> "") container)
            "Empty container identity" in
        Container_released
    | _ -> Error "Unknown Add-on cleanup result" in
  id, outcome

let detach_declaration ~instance_id json =
  let* () = check json in
  let* _, body = unwrap_v2_or_raw json in
  let* _ = cleanup ~instance_id body in
  let* declaration = required_object_field body "declaration" in
  let+ () = check declaration in
  declaration

let decode_retain ~instance_id json =
  let* id, outcome = cleanup ~instance_id json in
  match outcome with
  | Native_retained -> Ok (Resources_retained id)
  | Native_released -> Ok (Already_released id)
  | Container_released | Never_created -> Error "Expected a native cleanup result"

let published json =
  let* artifact = required_object_field json "keeper_artifact" in
  let* blob = required_object_field artifact "_blob" in
  let* sha = required_string_field blob "sha256" in
  let* bytes = required_nonnegative_int_field blob "bytes" in
  let* _ = required_nonblank_string blob "mime" in
  require (bytes > 0 && is_lowercase_sha256_hex sha) "Missing published artifact"

let recipient ~keeper_name ~broadcast ~request_id row =
  match keeper_name, broadcast, request_id with
  | Some keeper, false, None ->
      let keeper = String.trim keeper in
      let* () = expect row "destination" "keeper" in
      let* () = expect row "keeper_name" keeper in
      let* () = require (not (has_field row "request_id")) "Conflicting Broadcast id" in
      Ok (Some keeper)
  | None, true, Some request_id ->
      let* () = expect row "destination" "broadcast" in
      let* () = expect row "request_id" (String.trim request_id) in
      let* () = require (not (has_field row "keeper_name")) "Conflicting recipient" in
      Ok None
  | (Some _ | None), _, (Some _ | None) -> Error "Unknown evidence destination"

let delivery_result ~keeper_name ~broadcast ~request_id json =
  if keeper_name = None && not broadcast && request_id = None && not (has_field json "delivery")
  then Ok Preserve_only
  else
    let* row = required_object_field json "delivery" in
    let* keeper = recipient ~keeper_name ~broadcast ~request_id row in
    let* status = required_string_field row "status" in
    match keeper, status with
    | _, "failed" ->
        let* _ = required_nonblank_string row "error" in
        Ok Delivery_failed
    | _, "outcome_unknown" ->
        let* _ = required_nonblank_string row "error" in
        Ok Delivery_outcome_unknown
    | None, "pending_commit" ->
        let* _ = required_nonblank_string row "detail" in
        Ok Delivery_pending_commit
    | Some keeper, "accepted" ->
        let* () = check row in
        let* () = published json in
        let* receipt = required_object_field row "receipt" in
        let* () = check receipt in
        let* () = expect receipt "tool_name" "masc_keeper_msg" in
        let* _ = required_member receipt "data" in
        let* disposition = required_string_field receipt "disposition" in
        (match disposition with
         | "completed" -> Ok (Keeper_accepted keeper)
         | "deferred" -> Ok (Keeper_deferred keeper)
         | _ -> Error "Keeper did not acknowledge the evidence")
    | None, "committed" ->
        let* () = check row in
        let* () = published json in
        let* receipt = required_object_field row "receipt" in
        let* () = check receipt in
        let* ok = required_bool_field receipt "ok" in
        let* _ = required_nonblank_string receipt "request_id" in
        let* _ = required_nonnegative_int_field receipt "seq" in
        let* () = expect receipt "fanout_state" "durable_admitted" in
        let* () = require ok "Workspace did not accept the broadcast" in
        Ok Broadcast_committed
    | (None | Some _), _ -> Error "Unknown Add-on delivery status"

let decode_evidence ~instance_id ~row_ids ~keeper_name ~broadcast ~request_id json =
  let* () = check json in
  let* () = expect json "instance_id" (String.trim instance_id) in
  let* rows = required_string_list json "row_ids" in
  let* count = required_nonnegative_int_field json "row_count" in
  (* The server collects ids in reverse order. Compare the exact sets,
     rejecting duplicates even when the reported count agrees with them. *)
  let requested = List.sort_uniq String.compare row_ids in
  let* () = require
      (count > 0 && count = List.length rows && count = List.length row_ids
       && List.for_all (fun id -> String.trim id <> "") rows
       && List.length requested = count && List.sort String.compare rows = requested)
      "Unexpected evidence rows" in
  let* evidence = required_object_field json "evidence" in
  let* sha = required_string_field evidence "sha256" in
  let* () = require (is_lowercase_sha256_hex sha) "Invalid evidence digest" in
  let* () = expect evidence "uri" ("lane-evidence:" ^ sha) in
  let* _ = required_nonblank_string evidence "path" in
  let delivery = delivery_result ~keeper_name ~broadcast ~request_id json
      |> Result.value ~default:Delivery_unconfirmed in
  Ok (Evidence_stored { count; delivery })
