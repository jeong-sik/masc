(** In-memory backend implementation used by tests and local ephemeral state. *)

open Backend_types

type t = {
  data: (string, string) Hashtbl.t;
  mutex: Eio.Mutex.t;
}

(** Eio_guard-based dual-mode mutex for pre/post Eio runtime.
    Skips locking when Eio runtime is not yet active (e.g. unit tests). *)
let with_lock t f = Eio_guard.with_mutex t.mutex f

let create () = {
  data = Hashtbl.create 64;
  mutex = Eio.Mutex.create ();
}

(* Shared instances keyed by base_path; ensures multiple configs for the
   same directory share state (matching FileSystem backend semantics).
   Used by tests that create multiple Workspace.default_config for one tmpdir. *)
let shared_instances : (string, t) Hashtbl.t = Hashtbl.create 8

(* Serializes the find→create→replace below: OCaml 5 domains preempt
   without suspension points, so pool-domain fibers can interleave here and
   mint two instances for one directory, leaving the loser's state diverged
   from the shared cache. Stdlib.Mutex, not Eio.Mutex: tests reach this
   before Eio_main.run and from non-Eio domains, where an Eio lock either
   silently skips or raises Non_eio_mutex_context (5ec4d5ff6b / #49900). *)
let shared_instances_mutex = Stdlib.Mutex.create ()

let get_or_create ~base_path =
  Stdlib.Mutex.protect shared_instances_mutex (fun () ->
    match Hashtbl.find_opt shared_instances base_path with
    | Some t -> t
    | None ->
      let t = create () in
      Hashtbl.replace shared_instances base_path t;
      t)

let get t key =
  with_lock t (fun () ->
    match Hashtbl.find_opt t.data key with
    | Some v -> Ok v
    | None -> Error (NotFound key))

let set t key value =
  with_lock t (fun () ->
    Hashtbl.replace t.data key value;
    Ok ())

let exists t key =
  with_lock t (fun () ->
    Hashtbl.mem t.data key)

let delete t key =
  with_lock t (fun () ->
    if Hashtbl.mem t.data key
    then (
      Hashtbl.remove t.data key;
      Ok ())
    else Error (NotFound key))

let delete_if_value t key ~expected =
  with_lock t (fun () ->
    match Hashtbl.find_opt t.data key with
    | Some current when String.equal current expected ->
        Hashtbl.remove t.data key;
        true
    | Some _ | None -> false)

let list_keys t ~prefix =
  with_lock t (fun () ->
    let keys =
      Hashtbl.fold
        (fun k _ acc -> if String.starts_with k ~prefix then k :: acc else acc)
        t.data
        []
    in
    Ok keys)

let clear t =
  with_lock t (fun () ->
    Hashtbl.clear t.data)
