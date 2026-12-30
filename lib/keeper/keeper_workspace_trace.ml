type call =
  { tool : string
  ; task : Keeper_id.Task_id.t option
  ; turn_kind : Turn_record.turn_kind option
  }
type receipt = { at : float; call : call option }

let scope : (string * string * call) Eio.Fiber.key = Eio.Fiber.create_key ()

let with_tool ~base_path ~keeper_name ~tool
      ~(source : Keeper_tool_call_log_context.turn_context option) f =
  match Fs_compat.execution_context () with
  | Non_eio -> f ()
  | Eio_fiber ->
    let task = Option.bind source (fun context ->
      Option.bind context.task_id (fun id -> Result.to_option (Keeper_id.Task_id.of_string id))) in
    let turn_kind = Option.bind source (fun context -> context.turn_kind) in
    Eio.Fiber.with_binding scope (base_path, keeper_name, { tool; task; turn_kind }) f
;;

let context ~base_path ~keeper_name =
  match Fs_compat.execution_context () with
  | Non_eio -> None
  | Eio_fiber ->
    match Eio.Fiber.get scope with
    | Some (path, name, call) when String.equal path base_path && String.equal name keeper_name ->
      Some call
    | Some _ | None -> None
;;

type t =
  { lock : Stdlib.Mutex.t
  ; active : (string, receipt) Hashtbl.t
  ; mutable latest : (string * receipt) option
  }

let create () = { lock = Stdlib.Mutex.create (); active = Hashtbl.create 1; latest = None }

let with_channel t ~base_path ~keeper_name f =
  let ticket = Random_id.hex ~bytes:16 in
  let call = context ~base_path ~keeper_name in
  let writing () =
    let receipt = { at = Time_compat.now (); call } in
    Stdlib.Mutex.protect t.lock (fun () ->
      Hashtbl.replace t.active ticket receipt;
      t.latest <- Some (ticket, receipt))
  in
  Fun.protect
    ~finally:(fun () -> Stdlib.Mutex.protect t.lock (fun () -> Hashtbl.remove t.active ticket))
    (fun () -> f ~ticket ~writing)
;;

let find t ~ticket =
  Stdlib.Mutex.protect t.lock (fun () ->
    match t.latest with
    | Some (key, receipt) when String.equal key ticket -> Some receipt
    | Some _ | None -> Hashtbl.find_opt t.active ticket)
;;
