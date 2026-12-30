type source =
  | Builtin
  | Attached of
      { provider_id : string
      ; endpoint : string
      ; remote_name : string
      }

type surface_entry =
  { source : source
  ; schema : Agent_core.Types.tool_schema
  }

type error =
  | Invalid_snapshot of string
  | Work_scope_unavailable of string

let error_to_string = function
  | Invalid_snapshot detail -> "invalid outstanding tool-load receipts: " ^ detail
  | Work_scope_unavailable detail -> "tool load could not read its current work scope: " ^ detail
;;

module Names = Map.Make (String)

type load =
  { keeper_turn : int
  ; tool_use_id : string
  ; turn : int
  ; planned_index : int
  }

type compaction_epoch =
  | No_epoch
  | Epoch of int
  | Unreadable

type scope =
  { trace_id : Keeper_id.Trace_id.t
  ; task_id : Keeper_id.Task_id.t option
  ; surface_sha256 : Agent_core_sha256.t
  ; compaction_epoch : compaction_epoch
  }

type snapshot =
  { scope : scope
  ; pending : load Names.t
  }

type restored =
  { context : Agent_core.Context.t
  ; snapshot : snapshot option
  }

type lock =
  | Sync of Mutex.t
  | Async of Eio.Mutex.t

type t =
  { context : Agent_core.Context.t
  ; lock : lock
  ; bound_keeper_turn : int
  ; current_task_id : unit -> (Keeper_id.Task_id.t option, string) result
  ; current_compaction_epoch : unit -> compaction_epoch
  ; mutable snapshot : snapshot
  }

let context_key = "keeper_tool_loads_within_compaction_epoch"
open Result.Syntax

let nonempty_string json name =
  let* value = Json_util.require_string json name in
  if String.trim value = "" then Error (name ^ " must not be blank") else Ok value
;;

let nonnegative_int json name =
  let* value = Json_field.int json name |> Json_field.require in
  if value < 0 then Error (name ^ " must be nonnegative") else Ok value
;;

let decode_load json =
  let* (_ : (string * Yojson.Safe.t) list) =
    Json_decode_fields.object_fields
      ~context:"tool load"
      ~required:[ "name"; "keeper_turn"; "tool_use_id"; "turn"; "planned_index" ]
      json
  in
  let* name = nonempty_string json "name" in
  let* keeper_turn = nonnegative_int json "keeper_turn" in
  let* tool_use_id = nonempty_string json "tool_use_id" in
  let* turn = nonnegative_int json "turn" in
  let* planned_index = nonnegative_int json "planned_index" in
  Ok (name, { keeper_turn; tool_use_id; turn; planned_index })
;;

let decode_compaction_epoch = function
  | `Assoc fields as json ->
    let* kind = Json_util.require_string json "kind" in
    (match kind with
     | "none" ->
       let* () =
         Json_decode_fields.object_members
           ~context:"compaction_epoch"
           ~required:[ "kind" ]
           fields
       in
       Ok No_epoch
     | "epoch" ->
       let* () =
         Json_decode_fields.object_members
           ~context:"compaction_epoch"
           ~required:[ "kind"; "id" ]
           fields
       in
       let* id = nonnegative_int json "id" in
       Ok (Epoch id)
     | "unreadable" ->
       let* () =
         Json_decode_fields.object_members
           ~context:"compaction_epoch"
           ~required:[ "kind" ]
           fields
       in
       Ok Unreadable
     | other -> Error ("unknown compaction_epoch kind " ^ other))
  | _ -> Error "compaction_epoch must be an object"
;;

let compaction_epoch_to_json = function
  | No_epoch -> `Assoc [ "kind", `String "none" ]
  | Epoch id -> `Assoc [ "kind", `String "epoch"; "id", `Int id ]
  | Unreadable -> `Assoc [ "kind", `String "unreadable" ]
;;

let decode_snapshot json =
  let* (_ : (string * Yojson.Safe.t) list) =
    Json_decode_fields.object_fields
      ~context:"tool load snapshot"
      ~required:[ "trace_id"; "task_id"; "surface_sha256"; "compaction_epoch"; "pending" ]
      json
  in
  let* trace_id = Json_util.require_string json "trace_id" in
  let* trace_id = Keeper_id.Trace_id.of_string trace_id in
  let* task_id =
    match Yojson.Safe.Util.member "task_id" json with
    | `Null -> Ok None
    | `String value -> Keeper_id.Task_id.of_string value |> Result.map Option.some
    | _ -> Error "task_id must be null or a Task id"
  in
  let* digest = Json_util.require_string json "surface_sha256" in
  let* surface_sha256 =
    Agent_core_sha256.of_hex digest
    |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
      "surface_sha256 must be a SHA-256 digest")
  in
  let* compaction_epoch =
    decode_compaction_epoch (Yojson.Safe.Util.member "compaction_epoch" json)
  in
  let* rows = Json_field.list json "pending" |> Json_field.require in
  let* pending =
    List.fold_left
      (fun acc row ->
         let* pending = acc in
         let* name, receipt = decode_load row in
         if Names.mem name pending
         then Error "pending contains a duplicate tool name"
         else Ok (Names.add name receipt pending))
      (Ok Names.empty)
      rows
  in
  Ok { scope = { trace_id; task_id; surface_sha256; compaction_epoch }; pending }
;;

let snapshot_to_json { scope; pending } =
  `Assoc
    [ "trace_id", `String (Keeper_id.Trace_id.to_string scope.trace_id)
    ; ( "task_id"
      , Option.fold
          ~none:`Null
          ~some:(fun id -> `String (Keeper_id.Task_id.to_string id))
          scope.task_id )
    ; "surface_sha256", `String (Agent_core_sha256.to_hex scope.surface_sha256)
    ; "compaction_epoch", compaction_epoch_to_json scope.compaction_epoch
    ; ( "pending"
      , `List
          (Names.bindings pending
           |> List.map (fun (name, receipt) ->
             `Assoc
               [ "name", `String name
               ; "keeper_turn", `Int receipt.keeper_turn
               ; "tool_use_id", `String receipt.tool_use_id
               ; "turn", `Int receipt.turn
               ; "planned_index", `Int receipt.planned_index
               ])) )
    ]
;;

let restore ~source ~target : (restored, error) result =
  let stored =
    Agent_core.Context.get_session source context_key
  in
  let* snapshot =
    match stored with
    | None -> Ok None
    | Some json ->
      decode_snapshot json
      |> Result.map Option.some
      |> Result.map_error (fun detail -> Invalid_snapshot detail)
  in
  (match stored with
   | None ->
     Agent_core.Context.delete_session target context_key
   | Some json ->
     Agent_core.Context.set_session target context_key json);
  Ok { context = target; snapshot }
;;

let source_to_json = function
  | Builtin -> `Assoc [ "kind", `String "builtin" ]
  | Attached { provider_id; endpoint; remote_name } ->
    `Assoc
      [ "kind", `String "attached"
      ; "provider_id", `String provider_id
      ; "endpoint", `String endpoint
      ; "remote_name", `String remote_name
      ]
;;

let surface_digest surface =
  Agent_core_sha256.digesti_string (fun emit ->
    (* Same initial size as Yojson.Safe.to_string; owned by this one call. *)
    let buffer = Buffer.create 256 in
    let emit_entry { source; schema } =
      `Assoc
        [ "source", source_to_json source
        ; "schema", Agent_core.Types.tool_schema_to_json schema
        ]
      |> Yojson.Safe.sort
      |> Yojson.Safe.to_string ~buf:buffer
      |> emit
    in
    let rec emit_entries = function
      | [] -> ()
      | [ entry ] -> emit_entry entry
      | entry :: rest ->
        emit_entry entry;
        emit ",";
        emit_entries rest
    in
    emit "[";
    emit_entries surface;
    emit "]")
;;

(* An unreadable epoch equals nothing, itself included: a load whose epoch was
   never read cannot show that the window it was made in is still the one
   being bound. *)
let equal_compaction_epoch a b =
  match a, b with
  | No_epoch, No_epoch -> true
  | Epoch a, Epoch b -> Int.equal a b
  | Unreadable, (No_epoch | Epoch _ | Unreadable)
  | (No_epoch | Epoch _), Unreadable
  | No_epoch, Epoch _
  | Epoch _, No_epoch -> false
;;

let equal_scope a b =
  Keeper_id.Trace_id.equal a.trace_id b.trace_id
  && Option.equal Keeper_id.Task_id.equal a.task_id b.task_id
  && Agent_core_sha256.equal a.surface_sha256 b.surface_sha256
  && equal_compaction_epoch a.compaction_epoch b.compaction_epoch
;;

let store context snapshot =
  Agent_core.Context.set_session
    context
    context_key
    (snapshot_to_json snapshot)
;;

(* Where a load stands relative to the Keeper turn now being bound. A load
   lives while the compaction epoch it was made in is the one being bound
   (the scope compares the epoch): the turn that made it may end before
   calling the tool, and no later turn of that epoch has to ask again. The
   tool array is the front of every request, so retiring an uncalled load at
   a turn boundary rewrote the cached prefix of the next turn; the epoch
   changes only when the window front moves, where that prefix is rewritten
   anyway (RFC a-request-part-sits-where-its-change-rate-fits §3.7). A tool
   actually called is carried by history, not by this state.

   The counter is the absolute Keeper-lane turn number the Keeper Owner
   allocated at turn entry ([Keeper_turn_allocation]); every turn of either
   lane takes a new one, whether it succeeds, fails or never commits. A
   provider attempt resumed inside the same turn binds under the same number,
   so its own loads stay. A load from a later turn than the one being bound
   belongs to no turn of this timeline. *)
type standing =
  | Loaded_up_to_this_turn
  | Loaded_after_this_turn

let standing ~keeper_turn (load : load) =
  if load.keeper_turn <= keeper_turn then Loaded_up_to_this_turn else Loaded_after_this_turn
;;

let outstanding ~keeper_turn pending =
  Names.filter
    (fun _ load ->
       match standing ~keeper_turn load with
       | Loaded_up_to_this_turn -> true
       | Loaded_after_this_turn -> false)
    pending
;;

let create
      ~(restored : restored)
      ~trace_id
      ~task_id
      ~keeper_turn
      ~current_compaction_epoch
      ~current_task_id
      ~surface
  =
  (* The surface is every schema the turn holds back, hundreds of kilobytes
     when services are attached. *)
  let surface_sha256 =
    Domain_pool_ref.submit_cpu_or_inline ~name:"Keeper_tool_load_receipts.surface_digest"
      (fun () -> surface_digest surface)
  in
  let compaction_epoch = current_compaction_epoch () in
  let scope = { trace_id; task_id; surface_sha256; compaction_epoch } in
  let snapshot =
    match restored.snapshot with
    | Some snapshot when equal_scope snapshot.scope scope ->
      { snapshot with pending = outstanding ~keeper_turn snapshot.pending }
    | Some _ | None -> { scope; pending = Names.empty }
  in
  let lock =
    match Agent_core.Context.concurrency_backend restored.context with
    | Agent_core.Context.Stdlib_mutex -> Sync (Mutex.create ())
    | Agent_core.Context.Eio_mutex -> Async (Eio.Mutex.create ())
  in
  store restored.context snapshot;
  { context = restored.context
  ; lock
  ; bound_keeper_turn = keeper_turn
  ; current_task_id
  ; current_compaction_epoch
  ; snapshot
  }
;;

let with_lock t f =
  match t.lock with
  | Sync lock ->
    (* A synchronous Context and the tool-set extension do not yield. *)
    Mutex.lock lock;
    Fun.protect f ~finally:(fun () -> Mutex.unlock lock)
  | Async lock ->
    (* A failed tool-set extension leaves the receipt snapshot unchanged, so
       the lock is only released. [use_rw] would poison it and prevent every
       later load or use. *)
    Eio.Mutex.use_ro lock (fun () -> Eio.Cancel.protect f)
;;

let pending_names t =
  with_lock t (fun () -> List.map fst (Names.bindings t.snapshot.pending))
;;

let publish t snapshot =
  store t.context snapshot;
  t.snapshot <- snapshot
;;

let loaded t ~invocation ~names ~apply =
  (* A turn commits its compaction while it composes a request, after this
     state was bound, so the epoch of a load is the one read now. Read before
     the lock: the store read yields, and a synchronous Context locks a
     [Mutex]. *)
  let read_now = t.current_compaction_epoch () in
  with_lock t (fun () ->
    let* task_id =
      t.current_task_id ()
      |> Result.map_error (fun detail -> Work_scope_unavailable detail)
    in
    let held = t.snapshot.scope in
    (* A read that fails says nothing about the window, so the epoch held
       stays, and the earlier loads with it. If a compaction was committed
       meanwhile, the next bind reads another epoch and drops them all. *)
    let compaction_epoch, same_window =
      match read_now with
      | Unreadable -> held.compaction_epoch, true
      | No_epoch | Epoch _ ->
        read_now, equal_compaction_epoch held.compaction_epoch read_now
    in
    let scope = { held with task_id; compaction_epoch } in
    let previous =
      if Option.equal Keeper_id.Task_id.equal held.task_id task_id
         && same_window
      then t.snapshot.pending
      else Names.empty
    in
    apply ();
    let receipt : load =
      { keeper_turn = t.bound_keeper_turn
      ; tool_use_id = Agent_core.Tool_contract.Invocation.tool_use_id invocation
      ; turn = Agent_core.Tool_contract.Invocation.turn invocation
      ; planned_index = Agent_core.Tool_contract.Invocation.planned_index invocation
      }
    in
    let pending =
      List.fold_left
        (fun pending name -> Names.add name receipt pending)
        previous
        names
    in
    publish t { scope; pending };
    Ok ())
;;

let dispatched t ~name =
  with_lock t (fun () ->
    if Names.mem name t.snapshot.pending
    then publish t { t.snapshot with pending = Names.remove name t.snapshot.pending })
;;
