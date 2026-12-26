(* See .mli. *)

type version =
  { device : int
  ; inode : int
  ; size : int
  ; mtime : float
  }

let version_of_stats stats =
  { device = stats.Unix.st_dev
  ; inode = stats.Unix.st_ino
  ; size = stats.Unix.st_size
  ; mtime = stats.Unix.st_mtime
  }
;;

let version_of_path path =
  match Unix.stat path with
  | stats -> Some (version_of_stats stats)
  | exception Unix.Unix_error _ -> None
;;

let same_version left right =
  left.device = right.device
  && left.inode = right.inode
  && left.size = right.size
  && Float.equal left.mtime right.mtime
;;

let same_stats_version (stats : Unix.stats) (version : version) =
  stats.Unix.st_dev = version.device
  && stats.Unix.st_ino = version.inode
  && stats.Unix.st_size = version.size
  && Float.equal stats.Unix.st_mtime version.mtime
;;

type 'a slot =
  { version : version option
  ; mutable value : 'a option
  ; mutable readers : int
  }

type 'a t =
  { slots : (string, 'a slot) Hashtbl.t
  ; mutex : Mutex.t
  }

let create () = { slots = Hashtbl.create 16; mutex = Mutex.create () }

type 'a lookup =
  | Kept of 'a
  | Decode of 'a slot

type 'a completion =
  | Publish of 'a
  | Leave_unfilled
  | File_changed

let lookup t path ~seen current =
  Mutex.protect t.mutex (fun () ->
    let attached = Hashtbl.find_opt t.slots path in
    if not (Option.equal ( == ) seen attached) then None
    else
      let slot =
        match attached with
        | Some slot when Option.equal same_version slot.version current -> slot
        | Some _ | None ->
          let slot = { version = current; value = None; readers = 0 } in
          Hashtbl.replace t.slots path slot;
          slot
      in
      match slot.value with
      | Some value -> Some (Kept value)
      | None ->
        slot.readers <- slot.readers + 1;
        Some (Decode slot))
;;

(* A change of version, a forget, or a writer publication detaches the old
   slot. Its readers can return their observations without publishing them. *)
let finish t path slot completion =
  Mutex.protect t.mutex (fun () ->
    match Hashtbl.find_opt t.slots path with
    | Some current when current == slot ->
      (match completion with
       | File_changed -> Hashtbl.remove t.slots path
       | Publish value ->
         slot.readers <- slot.readers - 1;
         slot.value <- Some value
       | Leave_unfilled ->
         slot.readers <- slot.readers - 1;
         if slot.readers = 0 && Option.is_none slot.value then Hashtbl.remove t.slots path)
    | Some _ | None -> ())
;;

let forget t path = Mutex.protect t.mutex (fun () -> Hashtbl.remove t.slots path)

let keep_written t path value =
  let written = version_of_path path in
  Mutex.protect t.mutex (fun () ->
    match written with
    | Some _ -> Hashtbl.replace t.slots path { version = written; value = Some value; readers = 0 }
    | None -> Hashtbl.remove t.slots path)
;;

let rec load_slow t path ~decode =
  (* A writer can publish while stat is in progress. Check the binding we
     saw before stat so a delayed read cannot displace the published value. *)
  let seen = Mutex.protect t.mutex (fun () -> Hashtbl.find_opt t.slots path) in
  let current = version_of_path path in
  match lookup t path ~seen current with
  | None -> load_slow t path ~decode
  | Some (Kept value) -> Ok value
  | Some (Decode slot) ->
    let completion = ref Leave_unfilled in
    Fun.protect ~finally:(fun () -> finish t path slot !completion) (fun () ->
      let decoded = decode () in
      (match decoded, current with
       | Ok value, Some before ->
         completion :=
           (match version_of_path path with
            | Some after when same_version before after -> Publish value
            | Some _ | None -> File_changed)
       | Ok _, None | Error _, (Some _ | None) -> ());
      decoded)
;;

(* Fast path for warm cache hits: stat once, acquire [t.mutex] once, and
   return the kept value directly without allocating a [version] record or
   [lookup] variant. Because this path never mutates [t.slots], it cannot
   displace a concurrent [keep_written] or [forget]; any miss, unfilled slot,
   version mismatch, or stat error falls back to [load_slow]. *)
let load t path ~decode =
  match Unix.stat path with
  | stats ->
    Mutex.lock t.mutex;
    (match Hashtbl.find t.slots path with
     | { version = Some cached; value = Some value; readers = _ }
       when same_stats_version stats cached ->
       Mutex.unlock t.mutex;
       Ok value
     | { version = Some _ | None; value = Some _ | None; readers = _ } ->
       Mutex.unlock t.mutex;
       load_slow t path ~decode
     | exception Not_found ->
       Mutex.unlock t.mutex;
       load_slow t path ~decode
     | exception exn ->
       let bt = Printexc.get_raw_backtrace () in
       Mutex.unlock t.mutex;
       Printexc.raise_with_backtrace exn bt)
  | exception Unix.Unix_error _ -> load_slow t path ~decode
;;

let keep_replacement t path version value =
  (* Reuse the reader's before/after check and slot invalidation. The value
     supplies the decode only when the actual path names the written inode. *)
  ignore (load t path ~decode:(fun () ->
    match version_of_path path with
    | Some current when same_version current version -> Ok value
    | Some _ | None -> Error ()))
;;

module Strict = struct
  type version =
    { device : int
    ; inode : int
    ; kind : Unix.file_kind
    ; size : int
    ; mtime : float
    ; ctime : float
    ; perm : int
    ; uid : int
    ; gid : int
    }

  let kind_tag = function
    | Unix.S_REG -> 0
    | Unix.S_DIR -> 1
    | Unix.S_CHR -> 2
    | Unix.S_BLK -> 3
    | Unix.S_LNK -> 4
    | Unix.S_FIFO -> 5
    | Unix.S_SOCK -> 6
  ;;

  let version_of_stats (stats : Unix.stats) =
    { device = stats.Unix.st_dev
    ; inode = stats.Unix.st_ino
    ; kind = stats.Unix.st_kind
    ; size = stats.Unix.st_size
    ; mtime = stats.Unix.st_mtime
    ; ctime = stats.Unix.st_ctime
    ; perm = stats.Unix.st_perm
    ; uid = stats.Unix.st_uid
    ; gid = stats.Unix.st_gid
    }
  ;;

  let stat_regular path =
    match Unix.stat path with
    | stats when Int.equal (kind_tag stats.Unix.st_kind) (kind_tag Unix.S_REG) ->
      Some (version_of_stats stats)
    | _stats -> None
    | exception Unix.Unix_error _ -> None
  ;;

  let lstat_regular path =
    match Unix.lstat path with
    | stats when Int.equal (kind_tag stats.Unix.st_kind) (kind_tag Unix.S_REG) ->
      Some (version_of_stats stats)
    | _stats -> None
    | exception Unix.Unix_error _ -> None
  ;;

  let lstat_directory path =
    match Unix.lstat path with
    | stats when Int.equal (kind_tag stats.Unix.st_kind) (kind_tag Unix.S_DIR) ->
      Some (version_of_stats stats)
    | _stats -> None
    | exception Unix.Unix_error _ -> None
  ;;

  let lstat_any path =
    match Unix.lstat path with
    | stats -> Some (version_of_stats stats)
    | exception Unix.Unix_error _ -> None
  ;;

  (* Wider than one step of the file clocks in use: APFS writes nanoseconds,
     ext4 steps by up to 4 ms. A disk that writes whole seconds, such as HFS+,
     is not supported. *)
  let settle_window_s = 0.05

  let settled ~now version =
    now -. version.mtime >= settle_window_s && now -. version.ctime >= settle_window_s
  ;;

  let same_version left right =
    left.device = right.device
    && left.inode = right.inode
    && Int.equal (kind_tag left.kind) (kind_tag right.kind)
    && left.size = right.size
    && Float.equal left.mtime right.mtime
    && Float.equal left.ctime right.ctime
    && left.perm = right.perm
    && left.uid = right.uid
    && left.gid = right.gid
  ;;

  let same_stats_version (stats : Unix.stats) (v : version) =
    stats.Unix.st_dev = v.device
    && stats.Unix.st_ino = v.inode
    && Int.equal (kind_tag stats.Unix.st_kind) (kind_tag v.kind)
    && stats.Unix.st_size = v.size
    && Float.equal stats.Unix.st_mtime v.mtime
    && Float.equal stats.Unix.st_ctime v.ctime
    && stats.Unix.st_perm = v.perm
    && stats.Unix.st_uid = v.uid
    && stats.Unix.st_gid = v.gid
  ;;

  type 'a slot =
    { version : version
    ; mutable value : 'a option
    ; mutable readers : int
    }

  type 'a t =
    { slots : (string, 'a slot) Hashtbl.t
    ; mutex : Mutex.t
    ; max_entries : int
    ; forget_gen : int Atomic.t
    }

  type read_stamp =
    { stamp_version : version
    ; stamp_forget_gen : int
    }

  let create ?(max_entries = 256) () =
    let max_entries = max 1 max_entries in
    { slots = Hashtbl.create (min max_entries 32)
    ; mutex = Mutex.create ()
    ; max_entries
    ; forget_gen = Atomic.make 0
    }
  ;;

  type 'a lookup =
    | Kept of 'a
    | Decode of 'a slot

  type 'a completion =
    | Publish of 'a
    | Leave_unfilled
    | File_changed

  let insert_slot_locked t path slot =
    if not (Hashtbl.mem t.slots path) && Hashtbl.length t.slots >= t.max_entries
    then Hashtbl.clear t.slots;
    Hashtbl.replace t.slots path slot
  ;;

  let lookup t path ~seen current =
    Mutex.protect t.mutex (fun () ->
      let attached = Hashtbl.find_opt t.slots path in
      if not (Option.equal ( == ) seen attached)
      then None
      else
        let slot =
          match attached with
          | Some slot when same_version slot.version current -> slot
          | Some _ | None ->
            let slot = { version = current; value = None; readers = 0 } in
            insert_slot_locked t path slot;
            slot
        in
        match slot.value with
        | Some value -> Some (Kept value)
        | None ->
          slot.readers <- slot.readers + 1;
          Some (Decode slot))
  ;;

  let finish t path slot completion =
    Mutex.protect t.mutex (fun () ->
      match Hashtbl.find_opt t.slots path with
      | Some current when current == slot ->
        (match completion with
         | File_changed -> Hashtbl.remove t.slots path
         | Publish value ->
           slot.readers <- slot.readers - 1;
           slot.value <- Some value
         | Leave_unfilled ->
           slot.readers <- slot.readers - 1;
           if slot.readers = 0 && Option.is_none slot.value
           then Hashtbl.remove t.slots path)
      | Some _ | None -> ())
  ;;

  let forget t path =
    Mutex.protect t.mutex (fun () ->
      Atomic.incr t.forget_gen;
      Hashtbl.remove t.slots path)
  ;;

  let clear t =
    Mutex.protect t.mutex (fun () ->
      Atomic.incr t.forget_gen;
      Hashtbl.clear t.slots)
  ;;

  let keep_written t path value =
    let written = stat_regular path in
    Mutex.protect t.mutex (fun () ->
      match written with
      | Some version ->
        insert_slot_locked t path { version; value = Some value; readers = 0 }
      | None -> Hashtbl.remove t.slots path)
  ;;

  let rec load_slow ~inspect ~on_hit t path ~decode =
    let seen = Mutex.protect t.mutex (fun () -> Hashtbl.find_opt t.slots path) in
    let now = Unix.gettimeofday () in
    match inspect path with
    | None ->
      (* Nothing here to keep, so nothing kept makes room for it. *)
      Mutex.protect t.mutex (fun () -> Hashtbl.remove t.slots path);
      decode ()
    | Some current ->
      (match lookup t path ~seen current with
       | None -> load_slow ~inspect ~on_hit t path ~decode
       | Some (Kept value) -> on_hit (); Ok value
       | Some (Decode slot) ->
         let completion = ref Leave_unfilled in
         Fun.protect ~finally:(fun () -> finish t path slot !completion) (fun () ->
           let decoded = decode () in
           (match decoded with
            | Ok value ->
              completion :=
                (match inspect path with
                 | Some after when same_version current after ->
                   if settled ~now current then Publish value else Leave_unfilled
                 | Some _ | None -> File_changed)
            | Error _ -> ());
           decoded))
  ;;

  let load_with ~stat_fn ~kind ~inspect ~on_hit t path ~decode =
    match stat_fn path with
    | stats when Int.equal (kind_tag stats.Unix.st_kind) (kind_tag kind) ->
      Mutex.lock t.mutex;
      (match Hashtbl.find t.slots path with
       | { version; value = Some value; readers = _ }
         when same_stats_version stats version ->
         Mutex.unlock t.mutex;
         on_hit ();
         Ok value
       | { version = _; value = Some _ | None; readers = _ } ->
         Mutex.unlock t.mutex;
         load_slow ~inspect ~on_hit t path ~decode
       | exception Not_found ->
         Mutex.unlock t.mutex;
         load_slow ~inspect ~on_hit t path ~decode
       | exception exn ->
         let bt = Printexc.get_raw_backtrace () in
         Mutex.unlock t.mutex;
         Printexc.raise_with_backtrace exn bt)
    | _stats -> load_slow ~inspect ~on_hit t path ~decode
    | exception Unix.Unix_error _ -> load_slow ~inspect ~on_hit t path ~decode
  ;;

  let load_regular t path ~decode =
    load_with ~stat_fn:Unix.stat ~kind:Unix.S_REG ~inspect:stat_regular ~on_hit:ignore t path ~decode
  ;;

  let load_lstat_regular ?(force = false) ?(on_hit = ignore) t path ~decode =
    if force then (
      forget t path;
      decode ())
    else
      load_with ~stat_fn:Unix.lstat ~kind:Unix.S_REG ~inspect:lstat_regular ~on_hit t path ~decode
  ;;

  let load_directory t path ~decode =
    load_with
      ~stat_fn:Unix.lstat ~kind:Unix.S_DIR ~inspect:lstat_directory ~on_hit:ignore t path ~decode
  ;;

  let find_regular t path =
    match Unix.stat path with
    | stats when Int.equal (kind_tag stats.Unix.st_kind) (kind_tag Unix.S_REG) ->
      Mutex.lock t.mutex;
      (match Hashtbl.find t.slots path with
       | { version; value = Some value; readers = _ }
         when same_stats_version stats version ->
         Mutex.unlock t.mutex;
         Some value
       | { version = _; value = Some _ | None; readers = _ } ->
         Mutex.unlock t.mutex;
         None
       | exception Not_found ->
         Mutex.unlock t.mutex;
         None
       | exception exn ->
         let bt = Printexc.get_raw_backtrace () in
         Mutex.unlock t.mutex;
         Printexc.raise_with_backtrace exn bt)
    | _stats -> None
    | exception Unix.Unix_error _ -> None
  ;;

  let stamp_regular t path =
    let stamp_forget_gen = Atomic.get t.forget_gen in
    let now = Unix.gettimeofday () in
    match stat_regular path with
    | Some stamp_version when settled ~now stamp_version ->
      Some { stamp_version; stamp_forget_gen }
    | Some _ | None -> None
  ;;

  let remember_regular t path stamp value =
    match stat_regular path with
    | Some after when same_version stamp.stamp_version after ->
      Mutex.protect t.mutex (fun () ->
        if Int.equal (Atomic.get t.forget_gen) stamp.stamp_forget_gen
        then
          insert_slot_locked
            t
            path
            { version = after; value = Some value; readers = 0 })
    | Some _ | None -> ()
  ;;

  module Paths = struct
    type state =
      | Missing
      | There of version

    type seen = (string * state) list

    (* [None] for what cannot stand for a value: a link says nothing of what
       it points at, and a path that cannot be examined may be anything. *)
    let state_of path =
      match Unix.lstat path with
      | { Unix.st_kind = Unix.S_REG | Unix.S_DIR; _ } as stats ->
        Some (There (version_of_stats stats))
      | { Unix.st_kind =
            Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
        ; _
        } -> None
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Some Missing
      | exception Unix.Unix_error _ -> None
    ;;

    let see ~started paths =
      let rec go seen = function
        | [] -> Some (List.rev seen)
        | path :: rest ->
          (match state_of path with
           | Some Missing -> go ((path, Missing) :: seen) rest
           | Some (There version) when settled ~now:started version ->
             go ((path, There version) :: seen) rest
           | Some (There _) | None -> None)
      in
      go [] paths
    ;;

    let unchanged seen =
      List.for_all
        (fun (path, before) ->
           match before, state_of path with
           | Missing, Some Missing -> true
           | There before, Some (There now) -> same_version before now
           | Missing, (Some (There _) | None) | There _, (Some Missing | None) -> false)
        seen
    ;;

    type ('key, 'a) t =
      { kept : ('key, seen * 'a) Hashtbl.t
      ; mutex : Mutex.t
      ; max_entries : int
      }

    let create ?(max_entries = 256) () =
      let max_entries = max 1 max_entries in
      { kept = Hashtbl.create (min max_entries 32); mutex = Mutex.create (); max_entries }
    ;;

    let forget t key = Mutex.protect t.mutex (fun () -> Hashtbl.remove t.kept key)

    let keep t key entry =
      Mutex.protect t.mutex (fun () ->
        if (not (Hashtbl.mem t.kept key)) && Hashtbl.length t.kept >= t.max_entries
        then Hashtbl.clear t.kept;
        Hashtbl.replace t.kept key entry)
    ;;

    let load t key ~paths ~decode =
      match Mutex.protect t.mutex (fun () -> Hashtbl.find_opt t.kept key) with
      | Some (seen, value) when unchanged seen -> Ok value
      | Some _ | None ->
        let started = Unix.gettimeofday () in
        let seen = Option.bind (paths ()) (see ~started) in
        let decoded = decode () in
        (match decoded, seen with
         | Ok value, Some seen when unchanged seen -> keep t key (seen, value)
         | (Ok _ | Error _), (Some _ | None) -> forget t key);
        decoded
    ;;
  end
end
