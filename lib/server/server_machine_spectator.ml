let machine_of_request_target target =
  match Uri.get_query_param (Uri.of_string target) "machine" with
  | None -> Ok None
  | Some value ->
    (match Machine_lane.of_wire value with
     | Some machine -> Ok (Some machine)
     | None -> Error ("unknown observer machine: " ^ value))

type step_error =
  | Unavailable of string
  | Outcome_unknown of string
  | Host_refusal of string

let step = ref (fun ~config ~machine ->
  match machine with
  | Machine_lane.Msx ->
      Machine_addon_host.call_shared ~config
        ~principal:Lane_addon_call_context.Operator
        ~name:(Msx_tool.name Msx_tool.Step)
        ~arguments:(`Assoc ["frames", `Int 18; "include_frame", `Bool true])
      |> Result.map ignore
      |> Result.map_error (function
        | Lane_addon_exports.Unavailable detail -> Unavailable detail
        | Lane_addon_exports.Outcome_unknown detail -> Outcome_unknown detail
        | Lane_addon_exports.Host_refusal
            (Lane_addon_call_context.Rejected detail | Lane_addon_call_context.Unavailable detail
            | Lane_addon_call_context.Activity_disabled detail
            | Lane_addon_call_context.Activity_unobserved detail) -> Host_refusal detail)
  | Machine_lane.Dos -> Ok ())

(* One lock for each machine of a workspace. The stream that holds it runs the
   machine's time; the others wait, and the next one goes on when it closes. *)
let turns : (string * Machine_lane.t, Eio.Mutex.t) Hashtbl.t = Hashtbl.create 2
let turns_mutex = Stdlib.Mutex.create ()

let turn ~config ~machine =
  let key = config.Workspace.base_path, machine in
  Stdlib.Mutex.protect turns_mutex (fun () ->
    match Hashtbl.find_opt turns key with
    | Some turn -> turn
    | None ->
        let turn = Eio.Mutex.create () in
        Hashtbl.add turns key turn;
        turn)

let start ~sw ~clock ~stop_promise ~machine ~config =
  if Eio.Promise.is_resolved stop_promise then ()
  else
    Eio.Fiber.fork ~sw (fun () ->
      try
        let rec tick () =
          match !step ~config ~machine with
          | Error (Unavailable detail) ->
              Log.Server.warn "machine spectator worker unavailable; retrying: %s" detail;
              Eio.Time.sleep clock 1.0;
              tick ()
          | Error (Outcome_unknown detail | Host_refusal detail) ->
              Log.Server.warn "machine spectator tick stopped: %s" detail
          | Ok () ->
              Eio.Time.sleep clock 0.3;
              tick ()
        in
        ignore (Eio.Fiber.first
          (fun () -> Eio.Promise.await stop_promise; `Observer_closed)
          (fun () ->
            Eio.Mutex.use_ro (turn ~config ~machine) (fun () ->
              Eio.Fiber.yield (); tick ());
            `Tick_stopped))
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn ->
          Log.Server.error "machine spectator fiber failed: %s"
            (Printexc.to_string exn))

module For_testing = struct
  let with_step replacement f =
    let previous = !step in
    step := replacement;
    Fun.protect ~finally:(fun () -> step := previous) f
end
