open Result.Syntax

module Pool = Managed_workspace_pool
module Worker = Server_workspace_pool_worker
module Config = Runtime_config_text

type action = Enable | Disable | Verify | Update_shim | Update_worker | Internet of bool
type rejection = Invalid | Busy | Changed | Protected | Unavailable
type phase = Running | Succeeded of float | Failed of float

type operation =
  { id : string
  ; action : action
  ; started : float
  ; progress : Worker.progress
  ; phase : phase
  }

type sample =
  { subject : string
  ; local_endpoints : Pool.local_endpoint list
  ; managed_endpoint : Exec_ssh_endpoint.t option
  ; at : float
  ; result : (Yojson.Safe.t, string) result
  }

type t =
  { sw : Eio.Switch.t
  ; base_path : string
  ; inspect : base_path:string -> selection:Pool.selection -> (Yojson.Safe.t, string) result
  ; prepare : task:Pool.web_task -> base_path:string -> selection:Pool.selection ->
      update:(Worker.progress -> unit) -> (int, string) result
  ; lock : Stdlib.Mutex.t
  ; terminal_scope : string
  ; mutable nonce : string
  ; mutable worker_changes : int
  ; mutable operation : operation option
  ; mutable sample : sample option
  ; mutable probing : bool
  }

let create ~sw ~base_path ~inspect ~prepare =
  { sw; base_path; inspect; prepare; lock = Stdlib.Mutex.create ()
  ; terminal_scope = Random_id.hex ~bytes:16
  ; nonce = Random_id.hex ~bytes:16; worker_changes = 0; operation = None; sample = None; probing = false }
;;

let locked t = Stdlib.Mutex.protect t.lock

let action_name = function
  | Enable -> "enable"
  | Disable -> "disable"
  | Verify -> "verify"
  | Update_shim -> "update_shim"
  | Update_worker -> "update_worker"
  | Internet true -> "internet_on"
  | Internet false -> "internet_off"
;;

let decode = function
  | `Assoc fields when List.length fields = 2 ->
    (match List.assoc_opt "action" fields, List.assoc_opt "revision" fields with
     | Some (`String "enable"), Some (`String rev) -> Ok (Enable, rev)
     | Some (`String "disable"), Some (`String rev) -> Ok (Disable, rev)
     | Some (`String "verify"), Some (`String rev) -> Ok (Verify, rev)
     | Some (`String "update_shim"), Some (`String rev) -> Ok (Update_shim, rev)
     | Some (`String "update_worker"), Some (`String rev) -> Ok (Update_worker, rev)
     | Some (`String "internet_on"), Some (`String rev) -> Ok (Internet true, rev)
     | Some (`String "internet_off"), Some (`String rev) -> Ok (Internet false, rev)
     | _ -> Error Invalid)
  | _ -> Error Invalid
;;

let running = function
  | Some { phase = Running; _ } -> true
  | Some { phase = Succeeded _ | Failed _; _ } | None -> false
;;

let operation_json op : Yojson.Safe.t =
  let phase, finished =
    match op.phase with
    | Running -> "running", `Null
    | Succeeded at -> "succeeded", `Float at
    | Failed at -> "failed", `Float at
  in
  `Assoc
    [ "id", `String op.id; "action", `String (action_name op.action)
    ; "started_at", `Float op.started; "finished_at", finished
    ; "phase", `String phase; "progress", Worker.progress_json op.progress ]
;;

let worker_memory_json (choice : Pool.selection) =
  let size memory declared =
    `Assoc
      [ "mib", `Int (Keeper_microvm_guest_size.memory_mib memory)
      ; "linux_mib", `Int Env_config_sandbox.Runtime.firecracker_worker_linux_mib
      ; "declared", `Bool declared ]
  in
  match choice.worker_memory with
  | Ok (Declared memory) -> size memory true
  | Ok (For_a_new_worker memory) -> size memory false
  | Error detail -> `Assoc [ "error", `String detail ]
;;

(* The review shows the size it would apply, so another size needs another
   review. *)
let revision t selection =
  Server_dashboard_http_v2_envelope.sha256_hex
    (String.concat "\000"
       [ t.nonce; Pool.revision selection; Bool.to_string (Pool.internet selection)
       ; Yojson.Safe.to_string (worker_memory_json selection) ])
;;

(* What a measurement is of. Turning the internet changes nothing it shows, so
   the resources stay on the screen when an operator presses the switch. *)
let measured_subject t selection =
  Server_dashboard_http_v2_envelope.sha256_hex
    (String.concat "\000"
       [ string_of_int t.worker_changes; Pool.revision selection
       ; Yojson.Safe.to_string (worker_memory_json selection) ])
;;

(* The preferences of the pool are part of its declaration, not of the worker
   that answers there. *)
let same_worker =
  Option.equal (fun (left : Exec_ssh_endpoint.t) (right : Exec_ssh_endpoint.t) ->
    Exec_ssh_endpoint.equal { left with channel = right.channel } right)
;;

let concerns_worker = function
  | Enable | Disable | Verify | Update_shim | Update_worker -> true
  | Internet _ -> false
;;

(* A setup confirmation is consumed even by a read-only guest check.
   An attached shell is bound to the worker registration and pool instead.
   Restarting the server also creates a new scope. *)
let terminal_revision t selection =
  Server_dashboard_http_v2_envelope.sha256_hex (t.terminal_scope ^ Pool.revision selection)
;;

let selection_json (choice : Pool.selection) =
  match choice.pool with
  | Config.No_pool -> if Option.is_some choice.marker then "disabled" else "empty"
  | Managed_pool { selected = true; _ } -> "default"
  | Managed_pool { selected = false; _ } -> "manual"
  | Operator_pool _ -> "operator"
;;

let source =
  match Source_identity.current with
  | None -> `Null
  | Some id -> `String (Source_identity.to_string id)
;;

let selection t =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Pool.read ~base_path:t.base_path with
    | Ok choice -> Ok choice
    | Error _ -> Error Unavailable)
;;

(* No switch, I/O or callbacks under the mutex. If the switch is already
   closing, fork can return without running the child at all. *)
let background t ~finish work =
  let entered = Atomic.make false in
  let rollback () = if not (Atomic.get entered) then finish () in
  Fun.protect ~finally:rollback (fun () ->
    Eio.Fiber.fork ~sw:t.sw (fun () ->
      Atomic.set entered true;
      Fun.protect ~finally:finish (fun () ->
        Eio.Fiber.yield ();
        work ())));
  Atomic.get entered
;;

let protect work =
  try work () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    Log.Server.warn "Workspace pool action failed: %s" (Printexc.to_string exn);
    Error "workspace pool unavailable"
;;

let refresh t = locked t (fun () -> t.sample <- None)

(* Coalesce tabs. Only readers on the resource screen trigger inspection. *)
let sample_interval = 5.

(* The helper reports stages, never the subprocess output or key paths.
   Keep the specific failing registration in the admin inventory. *)
let measurement_problem = function
  | Error detail -> Some detail
  | Ok (`Assoc fields) ->
    let stage label fields =
      match List.assoc_opt "reason" fields with
      | Some (`String code) -> Some (label ^ " " ^ String.escaped code)
      | Some _ | None -> None
    in
    let linked =
      match List.assoc_opt "linked" fields with
      | Some (`List rows) ->
        List.filter_map (function `Assoc row -> stage "linked" row | _ -> None) rows
      | Some _ | None -> []
    in
    (match Option.to_list (stage "worker" fields) @ List.sort_uniq String.compare linked with
     | [] -> None
     | issues -> Some (String.concat ", " issues))
  | Ok _ -> Some "worker inspection returned invalid data"
;;

let observe ?(refresh = false) t =
  let* choice = selection t in
  let now = Time_compat.now () in
  let snapshot, start_probe, subject =
    locked t (fun () ->
      let version = revision t choice in
      let subject = measured_subject t choice in
      let sample =
        match t.sample with
        | Some row when String.equal row.subject subject && same_worker row.managed_endpoint choice.managed_endpoint
                        && row.local_endpoints = choice.local_endpoints -> Some row
        | Some _ | None -> None
      in
      let due =
        match sample with
        | None -> true
        | Some row -> refresh || now < row.at || now -. row.at >= sample_interval
      in
      let observable =
        match choice.pool with
        | Config.Operator_pool _ -> choice.local_endpoints <> []
        | No_pool | Managed_pool _ -> true
      in
      let start = observable && due && not t.probing && not (running t.operation) in
      if start then t.probing <- true;
      let at, worker =
        match sample with
        | None -> `Null, `Null
        | Some { at; result = Ok data; _ } -> `Float at, data
        | Some { at; result = Error _; _ } ->
          `Float at, `Assoc ["state", `String "unavailable"]
      in
      let view = `Assoc
        [ "selection", `String (selection_json choice)
        ; "endpoint", (match choice.pool with
            | Operator_pool name -> `String name
            | Managed_pool _ -> `String Config.workspace_pool_name
            | No_pool -> `Null)
        ; "internet", `Bool (Pool.internet choice)
        ; "worker_memory", worker_memory_json choice
        ; "source", source; "revision", `String version
        ; "terminal_revision", `String (terminal_revision t choice)
        ; "server_started_at", `Float Server_routes_http_runtime_health_helpers.server_start_time
        ; "server_pid", `Int (Unix.getpid ())
        ; "operation", (match t.operation with None -> `Null | Some op -> operation_json op)
        ; "refreshing", `Bool t.probing; "observed_at", at; "worker", worker ]
      in
      view, start, subject)
  in
  if start_probe then (
    let finish () = locked t (fun () -> t.probing <- false) in
    ignore (background t ~finish (fun () ->
      let result = protect (fun () ->
        t.inspect ~base_path:t.base_path ~selection:choice) in
      let measured =
        { subject; local_endpoints = choice.local_endpoints
        ; managed_endpoint = choice.managed_endpoint; at = Time_compat.now (); result }
      in
      let previous = locked t (fun () ->
        let previous = t.sample in
        t.sample <- Some measured;
        previous)
      in
      let problem = measurement_problem result in
      if problem <> Option.bind previous (fun row -> measurement_problem row.result) then
        Option.iter (fun detail -> Log.Server.warn "Workspace pool measurement: %s" detail) problem) : bool));
  Ok snapshot
;;

let publish ~base_path ~edit =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match Runtime_config_commit.edit_config_text_if_changed ~runtime_config_path edit with
  | Error detail -> Error detail
  | Ok (Config_text_unchanged _) | Ok (Config_text_committed { durability = Durable; _ }) -> Ok ()
  | Ok (Config_text_committed { durability = Durability_unconfirmed _; _ }) ->
    Error "change visible but persistence unconfirmed"
;;

let perform t (expected : Pool.selection) action update =
  let base_path = t.base_path in
  let save change =
    update { Worker.stage = Saving; transfer = None };
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Pool.change ~base_path ~expected ~publish:(publish ~base_path) change)
  in
  let check task =
    let expected_port = Pool.expected_port expected in
    let* port = t.prepare ~task ~base_path ~selection:expected ~update in
    if expected_port <> 0 && expected_port <> port then Error "worker port changed"
    else Ok port
  in
  match action with
  | Disable -> save Disable
  | Internet wanted ->
    (* A lost answer can hide a change, and so can a failed save. After either
       one the worker is told what the file says now. *)
    let follow_file () =
      let* now =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () -> Pool.read ~base_path) in
      Result.map ignore
        (t.prepare ~task:(Pool.Turn_internet (Pool.internet now)) ~base_path ~selection:expected
           ~update:ignore)
    in
    let failed detail = function
      | Ok () -> Error detail
      | Error left -> Error (detail ^ "; the worker did not confirm the saved switch: " ^ left)
    in
    (match check (Pool.Turn_internet wanted) with
     | Error detail -> failed detail (follow_file ())
     | Ok _ ->
       match save (Internet wanted) with
       | Ok () -> Ok ()
       | Error detail ->
         let followed = follow_file () in
         if Result.is_error followed then update { Worker.stage = Worker.Worker; transfer = None };
         failed detail followed)
  | Enable ->
    let* port = check Pool.Check_guest in
    save (Enable_verified port)
  | Verify -> Result.map ignore (check Pool.Check_guest)
  | Update_shim -> Result.map ignore (check Pool.Replace_shim)
  | Update_worker -> Result.map ignore (check Pool.Replace_worker)
;;

let allowed (choice : Pool.selection) action =
  match choice.pool, action with
  | Operator_pool _, _ | No_pool, (Verify | Update_shim | Update_worker | Internet _) -> false
  | Managed_pool _, _ | No_pool, (Enable | Disable) -> true
;;

let start t input ~settled =
  let* action, expected_revision = decode input in
  let* choice = selection t in
  let op =
    { action; id = expected_revision; started = Time_compat.now ()
    ; progress = Worker.initial; phase = Running }
  in
  let next = Random_id.hex ~bytes:16 in
  let* () =
    locked t (fun () ->
      if running t.operation then Error Busy
      else if not (String.equal expected_revision (revision t choice)) then Error Changed
      else if not (allowed choice action) then Error Protected
      else (
        (* Consume the preview even when a failed request is replayed. *)
        t.nonce <- next;
        t.operation <- Some op;
        if concerns_worker action then (
          t.worker_changes <- t.worker_changes + 1;
          t.sample <- None);
        Ok ()))
  in
  let latest = ref op in
  let update progress =
    locked t (fun () ->
      latest := { !latest with progress };
      t.operation <- Some !latest)
  in
  let succeeded = ref false in
  let finish () =
    let at = Time_compat.now () in
    let phase = if !succeeded then Succeeded at else Failed at in
    locked t (fun () ->
      t.operation <- Some { !latest with phase };
      if concerns_worker action then t.sample <- None)
  in
  let work () =
    let result = protect (fun () -> perform t choice action update) in
    succeeded := Result.is_ok result;
    Result.iter_error (fun reason -> Log.Server.warn "Workspace pool %s: %s" (action_name action) reason) result;
    (* A secondary inventory or audit failure must not unwind the server
       switch or change the outcome of an already committed operation. *)
    ignore (protect (fun () -> settled action ~id:op.id ~success:!succeeded; Ok ())
            : (unit, string) result)
  in
  if background t ~finish work then Ok (operation_json op)
  else Error Unavailable
;;

type terminal_target =
  { worker : string
  ; keeper : string
  ; generation : string
  ; revision : string
  }

let assigned t target =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path:t.base_path target.keeper with
    | Error _ -> false
    | Ok defaults ->
      match defaults.sandbox_profile, Keeper_types_profile.normalize_remote_endpoint defaults.remote_endpoint with
      | Some Remote_ssh, Some name -> String.equal name Config.workspace_pool_name
      | Some Remote_ssh, None | (None | Some (Docker | Micro_vm)), _ -> false)
;;

let current t (choice : Pool.selection) target =
  Option.is_some choice.managed_endpoint
  && String.equal target.revision (terminal_revision t choice)
;;

let still_assigned t target =
  match selection t with
  | Error _ -> false
  | Ok choice -> assigned t target && current t choice target
;;

let observed_terminal target worker =
  let get key = function
    | `Assoc fields -> List.assoc_opt key fields
    | _ -> None
  in
  let matches guest =
    get "state" guest = Some (`String "running")
    && get "keeper" guest = Some (`String target.keeper)
    && get "generation" guest = Some (`String target.generation)
    && get "terminal" guest <> Some (`Bool true)
    && (match get "users" guest with Some (`Int n) -> n >= 0 | _ -> false)
  in
  get "state" worker = Some (`String "running")
  && get "name" worker = Some (`String target.worker)
  && match get "usage" worker with
     | Some usage when get "worker_current" usage = Some (`Bool true) ->
       (match get "guests" usage with Some (`List rows) -> List.exists matches rows | _ -> false)
     | Some _ | None -> false
;;

let terminal_selection t target =
  let* choice = selection t in
  if not (Keeper_config.validate_name target.keeper && assigned t target) then Error Protected
  else
    let* worker = locked t (fun () ->
      if not (current t choice target) then Error Changed
      else if running t.operation then Error Busy
      else match t.sample with
        | Some { subject; managed_endpoint; result; _ }
          when String.equal subject (measured_subject t choice)
               && same_worker managed_endpoint choice.managed_endpoint ->
          Result.map_error (fun _ -> Unavailable) result
        | Some _ | None -> Error Changed)
    in
    if observed_terminal target worker then Ok choice else Error Changed
;;
