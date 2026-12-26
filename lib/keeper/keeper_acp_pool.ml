type host_cwd = Isolated_per_spawn | Keeper_folder of string

type key =
  { keeper_name : string
  ; runtime_id : string
  ; tool_surface_sha256 : Agent_core_sha256.t
  ; process_config_sha256 : Agent_core_sha256.t
  ; cwd : host_cwd
  ; dangerously_skip_permissions : bool
  }

type 'a t =
  { by_keeper : (string, key * 'a) Hashtbl.t
  ; mutex : Mutex.t
  }

let create () = { by_keeper = Hashtbl.create 16; mutex = Mutex.create () }
let count t = Mutex.protect t.mutex (fun () -> Hashtbl.length t.by_keeper)

let find_opt t key =
  Mutex.protect t.mutex (fun () ->
    match Hashtbl.find_opt t.by_keeper key.keeper_name with
    | Some (saved, entry) when saved = key -> Some entry
    | Some _ | None -> None)

let install_for_keeper t ~key ~fresh ~is_alive ~close =
  let winner, discarded =
    Mutex.protect t.mutex (fun () ->
      match Hashtbl.find_opt t.by_keeper key.keeper_name with
      | Some (saved, entry) when saved = key && is_alive entry -> entry, Some fresh
      | previous ->
        Hashtbl.replace t.by_keeper key.keeper_name (key, fresh);
        fresh, Option.map snd previous)
  in
  Option.iter close discarded;
  winner

let evict_if_same t ~key ~target ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      match Hashtbl.find_opt t.by_keeper key.keeper_name with
      | Some (saved, entry) when saved = key && entry == target ->
        Hashtbl.remove t.by_keeper key.keeper_name;
        true
      | None | Some _ -> false)
  in
  if removed then close target

let evict_keeper_if t ~keeper_name ~matches ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      match Hashtbl.find_opt t.by_keeper keeper_name with
      | Some (_, entry) when matches entry ->
        Hashtbl.remove t.by_keeper keeper_name;
        Some entry
      | Some _ | None -> None)
  in
  Option.iter close removed

let evict_keeper t ~keeper_name ~close =
  evict_keeper_if t ~keeper_name ~matches:(fun _ -> true) ~close

let close_each close entries =
  let first_failure =
    List.fold_left (fun first entry ->
      match close entry with
      | () -> first
      | exception exn ->
        (match first with
         | Some _ -> first
         | None -> Some (exn, Printexc.get_raw_backtrace ())))
      None entries
  in
  match first_failure with
  | None -> ()
  | Some (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace

let close_owned_client ~close_client ~stop_owner =
  let attempt f =
    match f () with
    | value -> Ok value
    | exception exn -> Error (exn, Printexc.get_raw_backtrace ())
  in
  let closed = attempt close_client in
  let stopped = attempt stop_owner in
  match closed, stopped with
  | Ok value, Ok () -> value
  | Error (exn, backtrace), (Ok () | Error _) | Ok _, Error (exn, backtrace) ->
    Printexc.raise_with_backtrace exn backtrace

let evict_all t ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      let entries = Hashtbl.fold (fun _ (_, entry) acc -> entry :: acc) t.by_keeper [] in
      Hashtbl.clear t.by_keeper;
      entries)
  in
  close_each close removed

let evict_idle t ~now ~idle_ttl_s ~last_used_at ~is_busy ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      let stale =
        Hashtbl.fold (fun name (_, entry) acc ->
          if not (is_busy entry) && now -. last_used_at entry >= idle_ttl_s
          then (name, entry) :: acc else acc) t.by_keeper []
      in
      List.iter (fun (name, _) -> Hashtbl.remove t.by_keeper name) stale;
      stale)
  in
  close_each (fun (_, entry) -> close entry) removed
