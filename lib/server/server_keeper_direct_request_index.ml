module History = Keeper_direct_request_history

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
type t =
  { slots : (string, slot) Hashtbl.t
  ; queue : slot Eio.Stream.t
  ; mutable live : bool
  ; mutable clock : int
  }

(* This caps retained SQLite connections and queued receivers. One background
   worker processes the slice size already measured on the rollback journal. *)
let max_receivers = 16
let slice_rows = 2_048
let io ~name fn =
  match Domain_pool_ref.get () with
  | None -> Systhread_host.run ~label:__FUNCTION__ fn
  | Some _ -> Domain_pool_ref.submit_io_or_inline ~name fn
;;
let closing () = Keeper_chat_operation_store.Store_unavailable "direct request index is closing"

let close index =
  match io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.close_request_index index) with
  | Ok () -> ()
  | Error error -> Log.Dashboard.warn "direct request index release: %s" (Keeper_chat_operation_store.error_to_string error)
;;

let queue t slot index =
  slot.phase <- Building index;
  Eio.Stream.add t.queue slot
;;

let open_store path =
  io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.open_request_index ~path)
;;

let reopen t slot index =
  Eio.Cancel.protect (fun () ->
    close index;
    if t.live then
      match open_store slot.path with
      | Ok (Some current) -> queue t slot current
      | Ok None -> Hashtbl.remove t.slots slot.path
      | Error error -> slot.phase <- Failed error)
;;

let rec run t =
  let slot = Eio.Stream.take t.queue in
  (match slot.phase with
   | Building index ->
     let advance () =
       io ~name:__FUNCTION__ (fun () -> Keeper_chat_request_history.advance_request_history_index index ~scan_limit:slice_rows)
     in
     (match Pool_lane.with_background advance with
      | Ok (Keeper_chat_request_history.Index_advance_ready current) -> slot.phase <- Ready current
      | Ok (Keeper_chat_request_history.Index_advance_behind { index; _ }) -> queue t slot index
      | Ok Keeper_chat_request_history.Index_advance_changed -> reopen t slot index
      | Error error ->
        slot.phase <- Retiring_failure (index, error);
        Eio.Cancel.protect (fun () ->
          close index;
          slot.phase <- Failed error))
   | Opening | Ready _ | Retiring_failure _ | Failed _ -> ());
  Eio.Fiber.yield ();
  run t
;;

let release t =
  t.live <- false;
  let pins =
    Hashtbl.fold (fun _ slot pins ->
      match slot.phase with
      | Building index | Ready index | Retiring_failure (index, _) -> index :: pins
      | Opening | Failed _ -> pins) t.slots []
  in
  Hashtbl.clear t.slots;
  Pool_lane.with_background (fun () ->
    List.iter close pins)
;;

let create ~sw =
  let t =
    { slots = Hashtbl.create max_receivers; queue = Eio.Stream.create max_receivers
    ; live = true; clock = 0 }
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run (fun sw ->
      Eio.Switch.on_release sw (fun () -> release t);
      run t));
  t
;;

type admission = Admit | Evict of slot * Keeper_chat_request_history.request_index option | Saturated

let admit t =
  if Hashtbl.length t.slots < max_receivers then Admit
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
        t.slots None
    in
    match victim with
    | Some (slot, index) -> Evict (slot, index)
    | None -> Saturated
;;

let open_index t path evicted =
  let slot = { path; phase = Opening; readers = 0; used_at = t.clock } in
  Hashtbl.add t.slots path slot;
  Eio.Cancel.protect (fun () ->
    Option.iter close evicted;
    let opened = open_store path in
    if not t.live then (
      (match opened with Ok (Some index) -> close index | Ok None | Error _ -> ());
      Hashtbl.remove t.slots path;
      Error (closing ()))
    else
      match opened with
      | Ok (Some index) ->
        queue t slot index;
        Ok Indexing
      | Ok None ->
        Hashtbl.remove t.slots path;
        Ok (Page { History.entries = []; next_cursor = None })
      | Error error ->
        Hashtbl.remove t.slots path;
        Error error)
;;

let rec read_path t ~path ~sender ~before ~limit =
  t.clock <- t.clock + 1;
  match Hashtbl.find_opt t.slots path with
  | None ->
    (match admit t with
     | Admit -> open_index t path None
     | Evict (slot, index) ->
       Hashtbl.remove t.slots slot.path;
       open_index t path index
     | Saturated -> Error (Keeper_chat_operation_store.Store_unavailable "direct request index receiver capacity is busy"))
  | Some slot ->
    slot.used_at <- t.clock;
    (match slot.phase with
     | Opening | Building _ -> Ok Indexing
     | Retiring_failure (_, error) -> Error error
     | Failed error ->
       Hashtbl.remove t.slots path;
       Error error
     | Ready index ->
       slot.readers <- slot.readers + 1;
       let result =
         Fun.protect ~finally:(fun () -> slot.readers <- slot.readers - 1) (fun () ->
           io ~name:__FUNCTION__ (fun () -> History.read_covered index ~sender ~before ~limit))
       in
       if not t.live then Error (closing ())
       else
         (* A different read or the worker may have advanced, retired or
            replaced this slot while the SQLite read was in flight. Only
            the slot still owning the path can answer or queue work. *)
         match Hashtbl.find_opt t.slots path, slot.phase with
         | Some owner, Ready current when owner == slot && current == index ->
           (match result with
            | Ok (Keeper_chat_request_history.Covered_page page) -> Ok (Page page)
            | Ok (Keeper_chat_request_history.Covered_behind | Keeper_chat_request_history.Covered_source_changed) ->
              queue t slot index;
              Ok Indexing
            | Error _ as failure -> failure)
         | (None | Some _), (Opening | Building _ | Ready _ | Retiring_failure _ | Failed _) ->
           read_path t ~path ~sender ~before ~limit)
;;

let read t ~config ~receiver ~sender ~before ~limit =
  let open Result.Syntax in
  let* path = History.storage_path ~config ~receiver in
  if t.live then read_path t ~path ~sender ~before ~limit else Error (closing ())
;;
