let rec end_of_name path n =
  if n > 1 && path.[n - 1] = '/' then end_of_name path (n - 1) else n

let canonical path =
  let length = end_of_name path (String.length path) in
  let path = if length = String.length path then path else String.sub path 0 length in
  let rec resolve_dir dir suffix =
    match Unix.realpath dir with
    | real_dir -> List.fold_left Filename.concat real_dir suffix
    | exception Unix.Unix_error _ ->
        let parent = Filename.dirname dir in
        if String.equal parent dir
        then List.fold_left Filename.concat dir suffix
        else resolve_dir parent (Filename.basename dir :: suffix)
  in
  match path with
  | "" | "/" -> path
  | "." | ".." -> resolve_dir path []
  | _ -> Filename.concat (resolve_dir (Filename.dirname path) []) (Filename.basename path)

let directory_name = Masc_entry.(name Locks)
let suffix = ".lock"
let config_patch_name = "config-patch" ^ suffix
let sidecar path = path ^ suffix
let target path =
  if String.ends_with ~suffix path then Some (Filename.chop_suffix path suffix)
  else None

module Append = struct
  type entry =
    { mutex : Cross_context_mutex.t
    ; mutable users : int
    }

  let entries : (string, entry) Hashtbl.t = Hashtbl.create 0
  let mutex = Stdlib.Mutex.create ()
  let count () = Stdlib.Mutex.protect mutex (fun () -> Hashtbl.length entries)

  let acquire key =
    Stdlib.Mutex.protect mutex (fun () ->
      match Hashtbl.find_opt entries key with
      | Some entry ->
          entry.users <- entry.users + 1;
          entry
      | None ->
          let entry = { mutex = Cross_context_mutex.create (); users = 1 } in
          Hashtbl.add entries key entry;
          entry)

  let release key entry =
    Stdlib.Mutex.protect mutex (fun () ->
      entry.users <- entry.users - 1;
      if entry.users = 0 then Hashtbl.remove entries key)

  let use lock key f =
    let entry = acquire key in
    Fun.protect ~finally:(fun () -> release key entry) (fun () -> lock entry.mutex f)

  let with_canonical key f = use Cross_context_mutex.with_lock key f
  let try_with_canonical key f = use Cross_context_mutex.try_with_lock key f
end

let with_sidecar_mutexes ~try_with ~busy path f =
  let enter key run =
    let or_busy = Option.value ~default:busy in
    or_busy (try_with key (fun () -> or_busy (Append.try_with_canonical key run)))
  in
  let key = canonical path in
  enter key (fun () ->
    match target key with
    | None -> f ()
    | Some data -> enter data f)
