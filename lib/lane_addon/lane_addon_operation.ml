
type operation = Attach | List_live | Inspect | Inspect_live | Observe | Detach | Restart | Retain | Slice | Evidence | Act | Action_status
type error =
  | Request_rejected of string
  | Policy_rejected of string
  | Runtime_failed of string
  | Authorization_unread of string
let error_to_string = function
  | Request_rejected detail | Policy_rejected detail | Runtime_failed detail
  | Authorization_unread detail -> detail
let request_result result = Result.map_error (fun detail -> Request_rejected detail) result
let runtime_result result = Result.map_error (fun detail -> Runtime_failed detail) result
