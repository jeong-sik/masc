module Keeper_chat_request_history = Keeper_chat_request_history
module Keeper_chat_operation_store = Keeper_chat_operation_store
module History = Keeper_direct_request_history
module Epoch = Mcp_server.Workspace_scope_epoch

type observation = Page of History.page | Indexing

type phase =
  | Opening
  | Building of Keeper_chat_request_history.request_index
  | Ready of Keeper_chat_request_history.request_index
  | Retiring_failure of Keeper_chat_request_history.request_index * Keeper_chat_operation_store.error
  | Failed of Keeper_chat_operation_store.error

type slot =
  { path : string
  ; mutable phase : phase
  ; mutable readers : int
  ; mutable used_at : int
  }

(* The router owns these cells on its handler domain. Only the bounded
   SQLite calls below run on pool workers. *)
type generation =
  { scope : Mcp_server.workspace_scope
  ; is_current : unit -> bool
  ; slots : (string, slot) Hashtbl.t
  ; queue : slot Eio.Stream.t
  ; mutable live : bool
  ; mutable clock : int
  }

type t = { sw : Eio.Switch.t; mutable active : generation option }

(* This caps retained SQLite connections and queued receivers. One background
   worker processes the slice size already measured on the rollback journal. *)
let max_receivers = 16
let slice_rows = 2_048
let io ~name fn =
  match Domain_pool_ref.get () with
  | None -> Systhread_host.run ~label:__FUNCTION__ fn
  | Some _ -> Domain_pool_ref.submit_io_or_inline ~name fn
;;
let scope_changed () = Keeper_chat_operation_store.Store_unavailable "direct request workspace changed"
let is_live generation = generation.live && generation.is_current ()

let close index =
  match io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.close_request_index index) with
  | Ok () -> ()
  | Error error -> Log.Dashboard.warn "direct request index release: %s" (Keeper_chat_operation_store.error_to_string error)
;;

let queue generation slot index =
  slot.phase <- Building index;
  Eio.Stream.add generation.queue slot
;;

let open_store path =
  io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.open_request_index ~path)
;;

let reopen generation slot index =
  Eio.Cancel.protect (fun () ->
    close index;
    if is_live generation then
      match open_store slot.path with
      | Ok (Some current) -> queue generation slot current
      | Ok None -> Hashtbl.remove generation.slots slot.path
      | Error error -> slot.phase <- Failed error)
;;

let run generation =
  let rec next () =
    let slot = Eio.Stream.take generation.queue in
    if is_live generation then (
      (match slot.phase with
       | Building index ->
         let advance () =
           io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.advance_request_history_index index ~scan_limit:slice_rows)
         in
         (match Pool_lane.with_background advance with
          | Ok (Keeper_chat_request_history.Index_advance_ready current) -> slot.phase <- Ready current
          | Ok (Keeper_chat_request_history.Index_advance_behind { index; _ }) -> queue generation slot index
          | Ok Keeper_chat_request_history.Index_advance_changed -> reopen generation slot index
          | Error error ->
            slot.phase <- Retiring_failure (index, error);
            Eio.Cancel.protect (fun () ->
              close index;
              slot.phase <- Failed error))
       | Opening | Ready _ | Retiring_failure _ | Failed _ -> ());
      Eio.Fiber.yield ();
      next ())
  in
  next ()
;;

let release generation =
  generation.live <- false;
  let pins =
    Hashtbl.fold (fun _ slot pins ->
      match slot.phase with
      | Building index | Ready index | Retiring_failure (index, _) -> index :: pins
      | Opening | Failed _ -> pins) generation.slots []
  in
  Hashtbl.clear generation.slots;
  Pool_lane.with_background (fun () ->
    List.iter close pins)
;;

let create ~sw =
  let t = { sw; active = None } in
  Eio.Switch.on_release sw (fun () ->
    let active = t.active in
    t.active <- None;
    Option.iter release active);
  t
;;

let generation t ~state (scope : Mcp_server.workspace_scope) =
  let is_current () = Epoch.equal scope.epoch (Mcp_server.workspace_scope state).epoch in
  if not (is_current ()) then Error (scope_changed ())
  else
    match t.active with
    | Some active when active.live && Epoch.equal active.scope.epoch scope.epoch -> Ok active
    | Some _ | None ->
      Eio.Switch.check t.sw;
      let active =
        { scope; is_current; slots = Hashtbl.create max_receivers
        ; queue = Eio.Stream.create max_receivers; live = true; clock = 0 }
      in
      t.active <- Some active;
      Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
        Eio.Fiber.first
          (fun () -> Eio.Switch.run (fun sw ->
            Eio.Switch.on_release sw (fun () ->
              (match t.active with
               | Some current when current == active -> t.active <- None
               | Some _ | None -> ());
              release active);
            run active))
          (fun () -> Eio.Promise.await (Mcp_server.workspace_scope_replaced scope));
        `Stop_daemon);
      Ok active
;;

type admission = Admit | Evict of slot * Keeper_chat_request_history.request_index option | Saturated

let admit generation =
  if Hashtbl.length generation.slots < max_receivers then Admit
  else
    let victim =
      Hashtbl.fold (fun _ slot oldest ->
        let idle =
          match slot.phase with
          | Ready index when slot.readers = 0 -> Some (Some index)
          | Failed _ -> Some None
          | Opening | Building _ | Ready _ | Retiring_failure _ -> None
        in
        match idle with
        | Some index ->
          (match oldest with
           | Some (previous, _) when previous.used_at <= slot.used_at -> oldest
           | Some _ | None -> Some (slot, index))
        | None -> oldest)
        generation.slots None
    in
    match victim with
    | Some (slot, index) -> Evict (slot, index)
    | None -> Saturated
;;

let open_index generation path evicted =
  let slot = { path; phase = Opening; readers = 0; used_at = generation.clock } in
  Hashtbl.add generation.slots path slot;
  Eio.Cancel.protect (fun () ->
    Option.iter close evicted;
    let opened = open_store path in
    if not (is_live generation) then (
      (match opened with Ok (Some index) -> close index | Ok None | Error _ -> ());
      Hashtbl.remove generation.slots path;
      Error (scope_changed ()))
    else
      match opened with
      | Ok (Some index) ->
        queue generation slot index;
        Ok Indexing
      | Ok None ->
        Hashtbl.remove generation.slots path;
        Ok (Page { History.entries = []; next_cursor = None })
      | Error error ->
        Hashtbl.remove generation.slots path;
        Error error)
;;

let rec read_path generation ~path ~sender ~before ~limit =
  generation.clock <- generation.clock + 1;
  match Hashtbl.find_opt generation.slots path with
  | None ->
    (match admit generation with
     | Admit -> open_index generation path None
     | Evict (slot, index) ->
       Hashtbl.remove generation.slots slot.path;
       open_index generation path index
     | Saturated -> Error (Keeper_chat_operation_store.Store_unavailable "direct request index receiver capacity is busy"))
  | Some slot ->
    slot.used_at <- generation.clock;
    (match slot.phase with
     | Opening | Building _ -> Ok Indexing
     | Retiring_failure (_, error) -> Error error
     | Failed error ->
       Hashtbl.remove generation.slots path;
       Error error
     | Ready index ->
       slot.readers <- slot.readers + 1;
       let result =
         Fun.protect ~finally:(fun () -> slot.readers <- slot.readers - 1) (fun () ->
           io ~name:__FUNCTION__ (fun () -> History.read_covered index ~sender ~before ~limit))
       in
       if not (is_live generation) then Error (scope_changed ())
       else
         (* A different read or the worker may have advanced, retired or
            replaced this slot while the SQLite read was in flight. Only
            the slot still owning the path can answer or queue work. *)
         match Hashtbl.find_opt generation.slots path, slot.phase with
         | Some owner, Ready current when owner == slot && current == index ->
           (match result with
            | Ok (Keeper_chat_request_history.Covered_page page) -> Ok (Page page)
            | Ok (Keeper_chat_request_history.Covered_behind | Keeper_chat_request_history.Covered_source_changed) ->
              queue generation slot index;
              Ok Indexing
            | Error _ as failure -> failure)
         | (None | Some _), (Opening | Building _ | Ready _ | Retiring_failure _ | Failed _) ->
           read_path generation ~path ~sender ~before ~limit)
;;

let read t ~state ~scope ~receiver ~sender ~before ~limit =
  let open Result.Syntax in
  let* path = History.storage_path ~config:scope.Mcp_server.config ~receiver in
  let* generation = generation t ~state scope in
  read_path generation ~path ~sender ~before ~limit
;;
