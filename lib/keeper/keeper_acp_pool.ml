type host_cwd = Isolated_per_spawn | Keeper_folder of string

type key =
  { keeper_name : string
  ; runtime_id : string
  ; tool_surface_sha256 : string
  ; process_config_sha256 : string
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

let evict_keeper t ~keeper_name ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      let previous = Hashtbl.find_opt t.by_keeper keeper_name in
      Hashtbl.remove t.by_keeper keeper_name;
      previous)
  in
  Option.iter (fun (_, entry) -> close entry) removed

let evict_all t ~close =
  let removed =
    Mutex.protect t.mutex (fun () ->
      let entries = Hashtbl.fold (fun _ (_, entry) acc -> entry :: acc) t.by_keeper [] in
      Hashtbl.clear t.by_keeper;
      entries)
  in
  List.iter close removed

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
  List.iter (fun (_, entry) -> close entry) removed
