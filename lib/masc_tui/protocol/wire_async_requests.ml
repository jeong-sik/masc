open Json_decode_fields
open Wire_common
open Result.Syntax

let async_requests_path = Async_requests_graphql_query.get_path

type async_request_row = {
  request_id : string;
  keeper_name : string;
  submitted_by : string;
  status : string;
  worker_ownership : string option;
  submitted_at : float option;
  elapsed_sec : float option;
}

type async_requests_counts = {
  active : int;
  runtime_owned : int;
  ownership_unknown : int;
  record_errors_count : int;
}

type async_requests_state =
  | Async_ready of async_requests_counts
  | Async_unavailable of {
      status : string;
      error_detail : string option;
    }

type async_requests_snapshot = {
  state : async_requests_state;
  requests : async_request_row list;
}

let async_request_status_label :
    Async_requests_graphql_t.async_request_phase -> string = function
  | Async_requests_graphql_t.QUEUED -> "queued"
  | RUNNING -> "running"

let async_worker_ownership_label :
    Async_requests_graphql_t.async_worker_ownership -> string = function
  | Async_requests_graphql_t.RUNTIME_OWNED -> "runtime_owned"
  | DISK_ONLY_OWNERSHIP_UNKNOWN -> "disk_only_ownership_unknown"

let decode_async_request_row (row : Async_requests_graphql_t.async_request) =
  let nonblank label value =
    if String.equal (String.trim value) "" then
      Error (Printf.sprintf "asyncRequests.requests[].%s must not be blank" label)
    else Ok value
  in
  let* request_id = nonblank "requestId" row.request_id in
  let* keeper_name = nonblank "keeperName" row.keeper_name in
  Ok
    {
      request_id;
      keeper_name;
      submitted_by = row.submitted_by;
      status = async_request_status_label row.status;
      worker_ownership = Some (async_worker_ownership_label row.worker_ownership);
      submitted_at = Some row.submitted_at;
      elapsed_sec = Some row.elapsed_sec;
    }

(* Why the broker could not list its active requests, in the words the
   screen prints after "Broker unavailable". *)
let async_requests_unavailable_detail
    (u : Async_requests_graphql_t.async_requests_unavailable) =
  let kind =
    match u.kind with
    | Async_requests_graphql_t.INVALID_BASE_PATH -> "invalid_base_path"
    | INVALID_CALLER -> "invalid_caller"
    | INVALID_REQUEST_ID -> "invalid_request_id"
    | CALLER_MISMATCH -> "caller_mismatch"
    | DIRECTORY_REJECTED -> "directory_rejected"
    | DIRECTORY_READ_FAILED -> "directory_read_failed"
  in
  match u.reason with None -> kind | Some reason -> kind ^ ": " ^ reason

let decode_async_requests json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Async_requests_graphql_t.query_root) =
    try
      Ok
        (Async_requests_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("asyncRequests GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("asyncRequests GraphQL JSON error: " ^ msg)
  in
  match root.Async_requests_graphql_t.async_requests with
  | Async_requests_graphql_t.AsyncRequestsUnavailable u ->
      Ok
        {
          state =
            Async_unavailable
              {
                status = "unavailable";
                error_detail = Some (async_requests_unavailable_detail u);
              };
          requests = [];
        }
  | AsyncRequestsReady ready ->
      let* requests =
        decode_list "asyncRequests.requests" decode_async_request_row
          ready.requests
      in
      let runtime_owned =
        List.length
          (List.filter
             (fun (r : Async_requests_graphql_t.async_request) ->
               match r.worker_ownership with
               | RUNTIME_OWNED -> true
               | DISK_ONLY_OWNERSHIP_UNKNOWN -> false)
             ready.requests)
      in
      let active = List.length requests in
      Ok
        {
          state =
            Async_ready
              {
                active;
                runtime_owned;
                ownership_unknown = active - runtime_owned;
                record_errors_count = ready.record_errors;
              };
          requests;
        }
