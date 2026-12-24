(** Runtime_params — Typed runtime parameter store.

    Architecture:
    - Each parameter has a [default] thunk (reads env_config at call time),
      an optional [override] cell, and [validate]/[serialize]/[deserialize] fns.
    - A global Eio.Mutex serializes writers and guards the registry Hashtbl.
      Reading one parameter takes no lock.
    - Persistence: atomic write to [.masc/runtime_params.json].
    - Audit: append to [.masc/param_audit.jsonl].

    @since 2.96.0 *)

(* ── helpers ─────────────────────────────────────────────────── *)

let sprintf = Printf.sprintf

(* ── types ───────────────────────────────────────────────────── *)

type param_meta = {
  description : string;
  value_type : string;
  min_value : Yojson.Safe.t option;
  max_value : Yojson.Safe.t option;
  (* The closed set of values a picker may offer, spelled the way
     [serialize] writes them. Empty means the value is not drawn from a
     closed set and the reader types it. A param whose domain is partly
     closed (a few names plus one parameterized form) lists the closed
     names here and still accepts the rest through [deserialize]. *)
  choices : string list;
}

type 'a param_entry = {
  key : string;
  default : unit -> 'a;
  validate : 'a -> (unit, string) result;
  serialize : 'a -> Yojson.Safe.t;
  deserialize : Yojson.Safe.t -> ('a, string) result;
  (* Writers serialize on [mu]; [get] reads this without the lock. *)
  override : 'a option Atomic.t;
}

(** Type-erased wrapper for the registry. *)
type erased = {
  key : string;
  current_json : unit -> Yojson.Safe.t;
  default_json : unit -> Yojson.Safe.t;
  has_override : unit -> bool;
  check_json : Yojson.Safe.t -> (unit, string) result;
  set_from_json : Yojson.Safe.t -> (unit, string) result;
  restore_from_json : Yojson.Safe.t -> (unit, string) result;
  clear_override : unit -> unit;
  meta : param_meta option;
}

type 'a param = 'a param_entry

type json_change =
  { old_value : Yojson.Safe.t
  ; new_value : Yojson.Safe.t
  }

let key (param : _ param) = param.key

(* ── global state ────────────────────────────────────────────── *)

(** Registry keyed by parameter name.
    Protected by [mu]. *)
let registry_tbl : (string, erased) Hashtbl.t = Hashtbl.create 64

(** Workspace base path used for automatic persistence and audit.
    Set via [initialize]; optional [?base_path] overrides it per call. *)
let global_base_path = Atomic.make None

(** Eio.Mutex that serializes writers and guards the registry Hashtbl. A
    parameter's override is read without it.
    Falls back to lock-free when Eio scheduler is absent (tests, init). *)
let mu = Eio.Mutex.create ()
let persist_mu = Eio.Mutex.create ()

let with_rw f = Eio_guard.with_mutex mu f
let with_ro f = Eio_guard.with_mutex_ro mu f
let with_persist_lock f = Eio_guard.with_mutex_ro persist_mu f

(* Run [f] exclusively under [mu] without poisoning [mu] when a caller-supplied
   [validate]/[serialize]/[deserialize]/[default] callback or duplicate-key check
   raises. *)
let with_rw_no_poison f =
  match
    with_rw (fun () ->
      try Ok (f ()) with
      | exn -> Error (exn, Printexc.get_raw_backtrace ()))
  with
  | Ok value -> value
  | Error (exn, bt) -> Printexc.raise_with_backtrace exn bt
;;

let initialize ~base_path = Atomic.set global_base_path (Some base_path)

let effective_base_path ?base_path () =
  match base_path with Some p -> Some p | None -> Atomic.get global_base_path

(* ── registration ────────────────────────────────────────────── *)

let register ~key ~default ~validate ~serialize ~deserialize ?restore_rejected ?meta () =
  let entry =
    { key; default; validate; serialize; deserialize; override = Atomic.make None }
  in
  let install v =
    Atomic.set entry.override (Some v);
    Ok ()
  in
  let checked json =
    let ( let* ) = Result.bind in
    let* v = entry.deserialize json in
    let* () = entry.validate v in
    Ok v
  in
  let check_json json = Result.map (fun _ -> ()) (checked json) in
  let set_from_json json = Result.bind (checked json) install in
  let restore_from_json json =
    match set_from_json json, restore_rejected with
    | (Error _ as rejected), Some recover ->
      (match recover json with
       | Some v -> install v
       | None -> rejected)
    | (Error _ as rejected), None -> rejected
    | Ok (), _ -> Ok ()
  in
  let erased =
    {
      key;
      current_json =
        (fun () ->
          let v =
            match Atomic.get entry.override with Some v -> v | None -> entry.default ()
          in
          entry.serialize v);
      default_json = (fun () -> entry.serialize (entry.default ()));
      has_override = (fun () -> Option.is_some (Atomic.get entry.override));
      check_json;
      set_from_json;
      restore_from_json;
      clear_override = (fun () -> Atomic.set entry.override None);
      meta;
    }
  in
  (* Check + insert under mutex to prevent TOCTOU race.
     At module init time, Eio scheduler may be absent — with_rw falls
     back to lock-free f() which is safe since init is single-threaded. *)
  with_rw_no_poison (fun () ->
    if Hashtbl.mem registry_tbl key then
      invalid_arg (sprintf "Runtime_params: duplicate key %S" key);
    Hashtbl.replace registry_tbl key erased);
  entry

(* ── persistence ─────────────────────────────────────────────── *)

let params_filename = "runtime_params.json"

let params_file base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    params_filename

let audit_filename = "param_audit.jsonl"

let audit_file base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    audit_filename

let ensure_dir path =
  let dir = Filename.dirname path in
  Fs_compat.mkdir_p dir

let change_observer : (key:string -> unit) Atomic.t = Atomic.make (fun ~key:_ -> ())

let install_change_observer observer = Atomic.set change_observer observer

let notify_changed ~key = (Atomic.get change_observer) ~key

(** Atomic write via rename.  Errors are logged but do not propagate
    — callers should not fail just because persistence is unavailable. *)

let persist ~base_path =
  try
    with_persist_lock (fun () ->
      let path = params_file base_path in
      ensure_dir path;
      let overrides =
        with_ro (fun () ->
          Hashtbl.fold
            (fun _key (erased : erased) acc ->
              if erased.has_override () then (erased.key, erased.current_json ()) :: acc
              else acc)
            registry_tbl [])
      in
      let json = `Assoc overrides in
      match Fs_compat.save_file_atomic path (Yojson.Safe.pretty_to_string json) with
      | Ok () -> ()
      | Error msg -> Log.Config.error "Runtime_params.persist atomic: %s" msg)
  with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
    Log.Config.error "Runtime_params.persist: %s" (Printexc.to_string exn)

let saved ~base_path key =
  match Yojson.Safe.from_string (Fs_compat.load_file (params_file base_path)) with
  | `Assoc overrides -> Ok (List.assoc_opt key overrides)
  | _ -> Error "the parameter file is not a JSON object"
  | exception (Sys_error detail | Yojson.Json_error detail) -> Error detail

let restore ~base_path =
  let path = params_file base_path in
  if Sys.file_exists path then (
    try
      let content = Fs_compat.load_file path in
      match Yojson.Safe.from_string content with
      | `Assoc pairs ->
          with_rw_no_poison (fun () ->
            List.iter
              (fun (key, json) ->
                match Hashtbl.find_opt registry_tbl key with
                | None ->
                    Log.Config.warn
                      "Runtime_params.restore: this build has no parameter %s; its saved value %s is not used"
                      key
                      (Yojson.Safe.to_string json)
                | Some erased -> (
                    match erased.restore_from_json json with
                    | Ok () -> ()
                    | Error msg ->
                        Log.Config.warn
                          "Runtime_params.restore: skipping %s: %s" key msg))
              pairs)
      | _ ->
          Log.Config.warn "Runtime_params.restore: invalid JSON in %s" path
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      Log.Config.error "Runtime_params.restore: %s" (Printexc.to_string exn))

(* ── audit ───────────────────────────────────────────────────── *)

let record_audit ~base_path ~key ~old_value ~new_value ?correlation_id ~actor () =
  let path = audit_file base_path in
  ensure_dir path;
  let entry =
    `Assoc
      ([ ("timestamp", `Float (Unix.gettimeofday ()));
         ("key", `String key);
         ("old_value", old_value);
         ("new_value", new_value);
         ("actor", `String actor);
       ]
      @ (match correlation_id with
         | Some id -> [ "correlation_id", `String id ]
         | None -> []))
  in
  Fs_compat.append_jsonl path entry

let recent_audit ~base_path n =
  let path = audit_file base_path in
  let all = Fs_compat.load_jsonl path in
  (* Take last n entries (most recent) *)
  let len = List.length all in
  if len <= n then List.rev all
  else
    all |> List.to_seq |> Seq.drop (len - n) |> List.of_seq |> List.rev

(* ── read / write ────────────────────────────────────────────── *)

(* A read takes no lock. The lock serializes writers; a reader needs one
   published value, which [Atomic.get] gives from any execution context.
   [default] is called with no lock held, so it must be callable from any
   Domain (see {!register}). *)
let get (entry : 'a param) =
  match Atomic.get entry.override with Some v -> v | None -> entry.default ()

let set ?base_path ?(actor = "system") (entry : 'a param) value =
  let result =
    with_rw_no_poison (fun () ->
      match entry.validate value with
      | Error msg -> Error (sprintf "validation failed for %s: %s" entry.key msg)
      | Ok () ->
          let old_value =
            entry.serialize
              (match Atomic.get entry.override with Some v -> v | None -> entry.default ())
          in
          Atomic.set entry.override (Some value);
          Ok (entry.key, old_value, entry.serialize value))
  in
  match result with
  | Error _ as e -> e
  | Ok (key, old_value, new_value) ->
      notify_changed ~key;
      (match effective_base_path ?base_path () with
      | None -> ()
      | Some base_path ->
          persist ~base_path;
          record_audit ~base_path ~key ~old_value ~new_value ~actor ());
      Ok ()

(* Caller holds [mu]. *)
let set_registered json (erased : erased) =
  let old_value = erased.current_json () in
  match erased.set_from_json json with
  | Error message -> Error message
  | Ok () -> Ok { old_value; new_value = erased.current_json () }

let with_registered key f =
  with_rw_no_poison (fun () ->
    match Hashtbl.find_opt registry_tbl key with
    | None -> Error (sprintf "unknown parameter: %s" key)
    | Some erased -> f erased)

let publish_change ?base_path ~actor key { old_value; new_value } =
  notify_changed ~key;
  match effective_base_path ?base_path () with
  | None -> ()
  | Some base_path ->
      persist ~base_path;
      record_audit ~base_path ~key ~old_value ~new_value ~actor ()

let set_by_key_with_change ?base_path ?(actor = "system") key json =
  let result = with_registered key (set_registered json) in
  Result.iter (publish_change ?base_path ~actor key) result;
  result

let set_by_key_if_current ?base_path ?(actor = "system") ~expected key json =
  let result =
    with_registered key (fun erased ->
      let current =
        if erased.has_override () then Some (erased.current_json ()) else None
      in
      if Option.equal Yojson.Safe.equal current expected
      then Result.map Option.some (set_registered json erased)
      else Ok None)
  in
  Result.iter (Option.iter (publish_change ?base_path ~actor key)) result;
  result

let check_by_key key json =
  match with_ro (fun () -> Hashtbl.find_opt registry_tbl key) with
  | None -> Error (sprintf "unknown parameter: %s" key)
  | Some erased -> erased.check_json json
;;

let set_by_key ?base_path ?actor key json =
  set_by_key_with_change ?base_path ?actor key json
  |> Result.map (fun _ -> ())
;;

let clear ?base_path ?(actor = "system") (entry : 'a param) =
  let key, old_value, new_value =
    with_rw_no_poison (fun () ->
      let old_value =
        entry.serialize
          (match Atomic.get entry.override with Some v -> v | None -> entry.default ())
      in
      Atomic.set entry.override None;
      (entry.key, old_value, entry.serialize (entry.default ())))
  in
  notify_changed ~key;
  match effective_base_path ?base_path () with
  | None -> ()
  | Some base_path ->
      persist ~base_path;
      record_audit ~base_path ~key ~old_value ~new_value ~actor ()

let clear_by_key_with_change ?base_path ?(actor = "system") key =
  let result =
    with_rw_no_poison (fun () ->
      match Hashtbl.find_opt registry_tbl key with
      | None -> Error (sprintf "unknown parameter: %s" key)
      | Some erased ->
          let old_value = erased.current_json () in
          erased.clear_override ();
          Ok { old_value; new_value = erased.default_json () })
  in
  match result with
  | Error _ as e -> e
  | Ok ({ old_value; new_value } as change) ->
      notify_changed ~key;
      (match effective_base_path ?base_path () with
      | None -> ()
      | Some base_path ->
          persist ~base_path;
          record_audit ~base_path ~key ~old_value ~new_value ~actor ());
      Ok change

let clear_by_key ?base_path ?actor key =
  clear_by_key_with_change ?base_path ?actor key
  |> Result.map (fun _ -> ())
;;

let registry () =
  with_ro (fun () ->
    Hashtbl.fold
      (fun _key (erased : erased) acc ->
        (erased.key, erased.current_json (), erased.default_json (),
         erased.has_override (), erased.meta) :: acc)
      registry_tbl [])
  |> List.sort (fun (a, _, _, _, _) (b, _, _, _, _) -> String.compare a b)
