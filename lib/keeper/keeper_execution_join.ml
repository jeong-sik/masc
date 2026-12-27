(* Durable observations cite canonical node identity directly. Only explicit
   non-journalled observations use an in-flight, weak product association. *)

module Invocation_table = Keeper_tool_invocation.Table

let table : string Invocation_table.t = Invocation_table.create 64
let lock = Mutex.create ()

let canonical_id invocation =
  Option.map Agent_core.Tool_contract.Occurrence.node_id
    (Agent_core.Tool_contract.Invocation.occurrence invocation)

let record ~invocation ~execution_id =
  match canonical_id invocation with
  | Some _ -> ()
  | None ->
  Mutex.lock lock;
  Fun.protect
    ~finally:(fun () -> Mutex.unlock lock)
    (fun () -> Invocation_table.replace table invocation execution_id)

let discard ~invocation =
  match canonical_id invocation with
  | Some _ -> ()
  | None ->
  Mutex.lock lock;
  Fun.protect
    ~finally:(fun () -> Mutex.unlock lock)
    (fun () -> Invocation_table.remove table invocation)

let peek ~invocation =
  match canonical_id invocation with
  | Some _ as identity -> identity
  | None ->
  Mutex.lock lock;
  Fun.protect
    ~finally:(fun () -> Mutex.unlock lock)
    (fun () -> Invocation_table.find_opt table invocation)

let take ~invocation =
  match canonical_id invocation with
  | Some _ as identity -> identity
  | None ->
  Mutex.lock lock;
  Fun.protect
    ~finally:(fun () -> Mutex.unlock lock)
    (fun () ->
      match Invocation_table.find_opt table invocation with
      | Some execution_id ->
        Invocation_table.remove table invocation;
        Some execution_id
      | None -> None)

module For_testing = struct
  let size () =
    Mutex.lock lock;
    Fun.protect
      ~finally:(fun () -> Mutex.unlock lock)
      (fun () ->
         Invocation_table.clean table;
         Invocation_table.length table)

  let clear () =
    Mutex.lock lock;
    Fun.protect
      ~finally:(fun () -> Mutex.unlock lock)
      (fun () -> Invocation_table.reset table)
end
