(* Request IDs are unique inside one runtime root's Keeper operation store.
   These process-wide registries share the owner's canonical base authority. *)
type operation_stream_key =
  { base_path : string; keeper_name : string; operation_id : string }

let operation_stream_key ~base_path ~keeper_name ~operation_id =
  { base_path = Keeper_registry_types.canonical_base_path_exn base_path
  ; keeper_name
  ; operation_id
  }


let ag_ui_terminal_event (event : Ag_ui.event) =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Run_finished _ | Run_error _ -> true
  | Run_started _ | Text_message_start _ | Text_message_content _
  | Text_message_end _ | Reasoning_start _ | Reasoning_message_start _
  | Reasoning_message_content _ | Reasoning_message_end _ | Reasoning_end _
  | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
  | Messages_snapshot _ | Custom _ -> false

type operation_live_sink = position:Chat_frame_position.t option -> Ag_ui.event -> unit

let operation_live_sinks :
  (operation_stream_key, (int * operation_live_sink) list) Hashtbl.t =
  Hashtbl.create 16
;;

let operation_live_sinks_mu = Stdlib.Mutex.create ()
let next_operation_live_sink_id = Atomic.make 0

let register_operation_live_sink ~base_path ~keeper_name ~operation_id sink =
  let key = operation_stream_key ~base_path ~keeper_name ~operation_id in
  let sink_id = Atomic.fetch_and_add next_operation_live_sink_id 1 in
  Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
    let current =
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> []
      | Some sinks -> sinks
    in
    Hashtbl.replace operation_live_sinks key ((sink_id, sink) :: current));
  fun () ->
    Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> ()
      | Some sinks ->
        let remaining = List.filter (fun (id, _) -> id <> sink_id) sinks in
        if remaining = []
        then Hashtbl.remove operation_live_sinks key
        else Hashtbl.replace operation_live_sinks key remaining)
;;

type operation_observer =
  operation_id:string -> position:Chat_frame_position.t option -> Ag_ui.event -> unit

let every_operation : operation_observer option Atomic.t = Atomic.make None
let observe_every_operation observer = Atomic.set every_operation (Some observer)

let publish_operation_live_event ~base_path ~keeper_name ~operation_id ~position event =
  Option.iter
    (fun (observe : operation_observer) -> observe ~operation_id ~position event)
    (Atomic.get every_operation);
  let key = operation_stream_key ~base_path ~keeper_name ~operation_id in
  let sinks =
    Stdlib.Mutex.protect operation_live_sinks_mu (fun () ->
      match Hashtbl.find_opt operation_live_sinks key with
      | None -> []
      | Some sinks -> sinks)
  in
  List.iter
    (fun (_, sink) ->
       try sink ~position event with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn
           "keeper_stream: operation live sink failed base=%s keeper=%s operation_id=%s error=%s"
           key.base_path key.keeper_name key.operation_id
           (Printexc.to_string exn))
    sinks
;;
