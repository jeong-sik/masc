type running =
  { host_sw : Eio.Switch.t
  ; fiber : Server_gateway_fiber.t
  }

type 'host t =
  { label : string
  ; switch_of : 'host -> Eio.Switch.t
  ; lifecycle : Eio.Mutex.t
  ; enabled_order : Server_config_commit_fence.t
  ; mutex : Stdlib.Mutex.t
  ; mutable host : 'host option
  ; mutable running : running option
  }

let create ~label ~switch_of =
  { label
  ; switch_of
  ; lifecycle = Eio.Mutex.create ()
  ; enabled_order = Server_config_commit_fence.create ()
  ; mutex = Stdlib.Mutex.create ()
  ; host = None
  ; running = None
  }
;;

let locked t f = Stdlib.Mutex.protect t.mutex f
let exclusively t f = Server_gateway_fiber.with_lifecycle_lock t.lifecycle f
let host t = locked t (fun () -> t.host)
let is_running t = locked t (fun () -> Option.is_some t.running)
let admits t order = Server_config_commit_fence.admits t.enabled_order order

let release t host =
  let released =
    locked t (fun () ->
      (match t.host with
       | Some current when current == host -> t.host <- None
       | Some _ | None -> ());
      match t.running with
      | Some running when running.host_sw == t.switch_of host ->
        t.running <- None;
        Some running
      | Some _ | None -> None)
  in
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await. *)
  Option.iter (fun running -> Server_gateway_fiber.cancel running.fiber) released
;;

let stop t =
  let previous =
    locked t (fun () ->
      let previous = t.running in
      t.running <- None;
      previous)
  in
  Option.iter
    (fun running ->
       Server_gateway_fiber.cancel running.fiber;
       Server_gateway_fiber.await running.fiber)
    previous
;;

let run t host prepare =
  let sw = t.switch_of host in
  let live () = Option.is_none (Eio.Switch.get_error sw) in
  if live () then begin
    stop t;
    if live () then
      Server_gateway_fiber.start ~sw
        ~register:(fun fiber ->
          locked t (fun () -> t.running <- Some { host_sw = sw; fiber }))
        ~unregister:(fun fiber ->
          locked t (fun () ->
            match t.running with
            | Some running when running.fiber == fiber -> t.running <- None
            | Some _ | None -> ()))
        ~on_stopped:(fun () ->
          Log.Server.info "stopped in-process %s gateway" t.label)
        (prepare ())
  end
;;

let start t host launch =
  exclusively t (fun () ->
    stop t;
    locked t (fun () -> t.host <- Some host);
    Eio.Switch.on_release (t.switch_of host) (fun () -> release t host);
    launch host)
;;

let on_live_host t ~no_host f =
  match host t with
  | None -> no_host ()
  | Some host when Option.is_some (Eio.Switch.get_error (t.switch_of host)) ->
    Error (t.label ^ " gateway host switch is shutting down")
  | Some host -> f host
;;
