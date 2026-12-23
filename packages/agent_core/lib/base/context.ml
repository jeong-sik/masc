(** Cross-turn shared state for agent execution.
    Inspired by Google ADK's session.state pattern.

    Uses Hashtbl internally, protected by either Eio.Mutex for Eio agent hot
    paths or Stdlib.Mutex for synchronous tests/serialization code.
    Values are Yojson.Safe.t for flexibility while maintaining serializability. *)

type mutex =
  | Stdlib_mu of Mutex.t
  | Eio_mu of Eio.Mutex.t

type t =
  { mu : mutex
  ; tbl : (string, Yojson.Safe.t) Hashtbl.t
  }

type scope =
  | App
  | User
  | Session
  | Temp
  | Custom of string

type concurrency_backend =
  | Stdlib_mutex
  | Eio_mutex

type decode_error = Expected_object

let decode_error_to_string = function
  | Expected_object -> "Context.of_json: expected JSON object"
;;

let create () : t = { mu = Eio_mu (Eio.Mutex.create ()); tbl = Hashtbl.create 16 }
let create_sync () : t = { mu = Stdlib_mu (Mutex.create ()); tbl = Hashtbl.create 16 }

let is_eio_backed ctx =
  match ctx.mu with
  | Eio_mu _ -> true
  | Stdlib_mu _ -> false
;;

let concurrency_backend ctx = if is_eio_backed ctx then Eio_mutex else Stdlib_mutex

(* Private: callers below supply only closed table/list operations. They must
   not suspend, perform I/O, or invoke user callbacks while either lock is held.
   A sync context can be passed to Agent.create; the constructor preserves its
   shared identity, so this boundary also applies when an Eio fiber uses it. *)
let with_lock ctx f =
  match ctx.mu with
  | Stdlib_mu mu ->
    Mutex.lock mu;
    Fun.protect f ~finally:(fun () -> Mutex.unlock mu)
  | Eio_mu mu -> Eio.Mutex.use_rw ~protect:true mu f
;;

let get (ctx : t) key = with_lock ctx (fun () -> Hashtbl.find_opt ctx.tbl key)
let set (ctx : t) key value = with_lock ctx (fun () -> Hashtbl.replace ctx.tbl key value)
let delete (ctx : t) key = with_lock ctx (fun () -> Hashtbl.remove ctx.tbl key)

let keys (ctx : t) =
  with_lock ctx (fun () -> Hashtbl.fold (fun k _ acc -> k :: acc) ctx.tbl [])
;;

let snapshot (ctx : t) =
  with_lock ctx (fun () ->
    Hashtbl.fold (fun k v acc -> (k, v) :: acc) ctx.tbl []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b))
;;

let scope_prefix = function
  | App -> "app:"
  | User -> "user:"
  | Session -> "session:"
  | Temp -> "temp:"
  | Custom raw ->
    let raw = String.trim raw in
    if raw = ""
    then "custom:"
    else if String.ends_with ~suffix:":" raw
    then raw
    else raw ^ ":"
;;

let scoped_key scope key = scope_prefix scope ^ key
let get_scoped (ctx : t) scope key = get ctx (scoped_key scope key)
let set_scoped (ctx : t) scope key value = set ctx (scoped_key scope key) value
let delete_scoped (ctx : t) scope key = delete ctx (scoped_key scope key)

let to_json (ctx : t) : Yojson.Safe.t =
  let pairs = snapshot ctx in
  `Assoc pairs
;;

let of_json ?(eio = false) (json : Yojson.Safe.t) : (t, decode_error) result =
  match json with
  | `Assoc pairs ->
    let ctx = if eio then create () else create_sync () in
    List.iter (fun (k, v) -> Hashtbl.replace ctx.tbl k v) pairs;
    Ok ctx
  | _ -> Error Expected_object
;;

let copy ?eio (ctx : t) : t =
  with_lock ctx (fun () ->
    let use_eio =
      match eio with
      | Some value -> value
      | None -> is_eio_backed ctx
    in
    let new_ctx = if use_eio then create () else create_sync () in
    Hashtbl.iter (fun k v -> Hashtbl.replace new_ctx.tbl k v) ctx.tbl;
    new_ctx)
;;
