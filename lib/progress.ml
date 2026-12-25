let sse_broadcast : (about:Sse_about.t -> Yojson.Safe.t -> unit) Atomic.t =
  Atomic.make (fun ~about:(_ : Sse_about.t) (_ : Yojson.Safe.t) -> ())
;;

let set_sse_callback callback = Atomic.set sse_broadcast callback

let notify ~task_id ~about ~progress ?message ?estimated_remaining () =
  match about with
  | None -> ()
  | Some about ->
    let optional name to_json = function
      | None -> []
      | Some value -> [ name, to_json value ]
    in
    let params =
      optional "estimatedRemaining" (fun seconds -> `Float seconds) estimated_remaining
      @ optional "message" (fun message -> `String message) message
      @ [ "taskId", `String task_id; "progress", `Float progress ]
    in
    let json =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "method", `String "notifications/progress"
        ; "params", `Assoc params
        ]
    in
    (try (Atomic.get sse_broadcast) ~about json with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn -> Log.Misc.error "SSE broadcast failed: %s" (Printexc.to_string exn))
;;

module Tracker = struct
  type t =
    { task_id : string
    ; about : Sse_about.t option
    ; total_steps : int
    ; mutable completed_steps : int
    ; start_time : float
    }

  let create ~task_id ~about ~total_steps =
    { task_id; about; total_steps; completed_steps = 0; start_time = Time_compat.now () }
  ;;

  (* An estimate from the first tenth of the work swings too much to show. *)
  let least_progress_to_estimate = 0.1

  let update t ~progress ?message () =
    let progress = Float.min 1.0 (Float.max 0.0 progress) in
    let estimated_remaining =
      if progress > least_progress_to_estimate
      then (
        let elapsed = Time_compat.now () -. t.start_time in
        Some (elapsed /. progress *. (1.0 -. progress)))
      else None
    in
    notify ~task_id:t.task_id ~about:t.about ~progress ?message ?estimated_remaining ()
  ;;

  let step t ?message () =
    t.completed_steps <- t.completed_steps + 1;
    if t.completed_steps > t.total_steps
    then
      Log.Misc.warn "WARNING: step called %d times but total_steps is %d (task=%s)"
        t.completed_steps t.total_steps t.task_id;
    update t
      ~progress:(Float.of_int t.completed_steps /. Float.of_int t.total_steps)
      ?message ()
  ;;

  let complete t ?message () = update t ~progress:1.0 ?message ()
end
