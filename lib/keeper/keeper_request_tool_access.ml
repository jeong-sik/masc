type history = Fresh | Attached | References_only
type fork_history = history Atomic.t

type t =
  { offered : Agent_core.Tool.t list
  ; loadable_names : string list
  ; supports_request_only_context : bool
  ; history : fork_history option
  }

type route = Direct | Discoverable | Unavailable

let contains tools name =
  List.exists (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name name) tools

let create ~offered ~deferred_names ~loader_alive =
  let loadable_names =
    if loader_alive && contains offered Tools.identity_tool_search_schema.name
    then deferred_names else [] in
  { offered; loadable_names; supports_request_only_context = false; history=None }

let offered access = access.offered
let with_request_only_context supports_request_only_context access =
  { access with supports_request_only_context }
let supports_request_only_context access = access.supports_request_only_context

let route access ~name =
  if contains access.offered name then Direct
  else if List.mem name access.loadable_names then Discoverable
  else Unavailable

(* One feedback cell per running turn. Request preparation and the writer
   of the provider's refusal may run on different domains. *)
let fork_history () = Atomic.make Fresh
let with_fork_history history access = {access with history=Some history}

let begin_request history =
  ignore (Atomic.compare_and_set history Attached Fresh : bool)
;;

let attach_previous access =
  match access.history with
  | None -> true
  | Some history ->
    ignore (Atomic.compare_and_set history Fresh Attached : bool);
    Atomic.get history = Attached
;;

let omit_previous history = Atomic.compare_and_set history Attached References_only
