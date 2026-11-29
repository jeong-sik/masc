(** Shared helpers for the MascWorkspace gRPC handlers (grpc_svc_*). *)

module T = Masc_grpc_types

(** Current timestamp in milliseconds. *)
let now_ms () = Int64.of_float (Unix.gettimeofday () *. 1000.0)

(** Epoch milliseconds for a stored RFC3339 agent timestamp. 0 is the wire
    "unset" sentinel: an unparsable stored string is reported as unset and
    logged, never dressed up as now. *)
let ms_of_iso value =
  match Time_codec.parse_rfc3339_opt value with
  | Some seconds -> Int64.of_float (seconds *. 1000.0)
  | None ->
    Log.Transport.warn "gRPC GetStatus: unparsable agent timestamp %S" value;
    0L
;;

(** Per-subscriber outbound buffer drop threshold.

    Reads [MASC_GRPC_STREAM_MAX_BUFFER] on each call so tests and
    operators can drive it without wiring in-process state.  The
    default 48 leaves headroom under the 64-slot stream capacity; a
    value at or above stream capacity effectively disables the gate
    and lets Grpc_eio.Stream itself decide (usually the wrong
    choice, but available for debugging). *)
let stream_max_buffer () =
  Env_config_core.get_int ~default:48 "MASC_GRPC_STREAM_MAX_BUFFER"
;;

let decode_request_or_raise ~rpc decode bytes =
  match decode bytes with
  | Ok req -> req
  | Error msg ->
    Log.Transport.warn "gRPC %s decode failed: %s" rpc msg;
    Grpc_core.Status.raise_error
      Grpc_core.Status.Invalid_argument
      (Printf.sprintf "%s request decode failed: %s" rpc msg)
;;

let task_assignee_of_status status =
  match Masc_domain.task_assignee_of_status status with
  | Some a -> a
  | None -> ""
;;

let task_info_of_task (task : Masc_domain.task) : T.task_info =
  { T.id = task.id
  ; title = task.title
  ; status = Masc_domain.string_of_task_status task.task_status
  ; assigned_to = task_assignee_of_status task.task_status
  ; priority = task.priority
  }
;;
