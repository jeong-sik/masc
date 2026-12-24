(** Asynchronous Keeper request wire codecs. *)

val async_requests_path : string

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

val decode_async_requests :
  Yojson.Safe.t -> (async_requests_snapshot, string) result
