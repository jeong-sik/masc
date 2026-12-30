type t = Runtime_attempt_dispatch.t =
  | Dispatched
  | Rejected_before_dispatch

let to_string = Runtime_attempt_dispatch.to_string

type contact = Local | Scope_probe | Input_count | Turn_request

let of_turn = function
  | Dispatched -> Turn_request
  | Rejected_before_dispatch -> Local

let provider = function
  | Local -> Rejected_before_dispatch
  | Scope_probe | Input_count | Turn_request -> Dispatched

let turn = function
  | Local | Scope_probe | Input_count -> Rejected_before_dispatch
  | Turn_request -> Dispatched

module Native = struct
  module Count = Llm_provider.Count_tokens_sync

  type t = { count : Count.dispatch; transport : bool Atomic.t }

  let create () = { count = Count.create_dispatch (); transport = Atomic.make false }
  let count_dispatch t = t.count
  let note_transport t = Atomic.set t.transport true

  let contact t =
    if Atomic.get t.transport then Turn_request
    else if Count.was_dispatched t.count then Input_count
    else Local
end
