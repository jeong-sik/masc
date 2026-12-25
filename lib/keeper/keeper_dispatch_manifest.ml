type t =
  { routing_run_id : string
  ; context : Keeper_runtime_manifest.turn_context option
  ; append : (Keeper_runtime_manifest.t -> unit) option
  ; started : Mtime.t
  ; mutable rows : int
  }

let start ?context ?append () =
  { routing_run_id = Random_id.hex ~bytes:16
  ; context
  ; append
  ; started = Mtime_clock.now ()
  ; rows = 0
  }
;;

let routing_run_id t = t.routing_run_id

let keeper_turn_id t =
  Option.bind t.context (fun context ->
    context.Keeper_runtime_manifest.manifest_keeper_turn_id)
;;

let nanoseconds_per_millisecond = 1_000_000L

let elapsed_ms t =
  let elapsed = Mtime.span t.started (Mtime_clock.now ()) |> Mtime.Span.to_uint64_ns in
  Int64.to_int (Int64.div elapsed nanoseconds_per_millisecond)
;;

let fields_of = function
  | None -> []
  | Some (`Assoc fields) -> fields
  | Some other -> [ "decision", other ]
;;

let emit t ~runtime_id ?status ?decision event =
  match t.context, t.append with
  | Some context, Some append ->
    t.rows <- t.rows + 1;
    let logical_seq = t.rows in
    let clock_refs =
      Keeper_runtime_manifest.clock_refs_for_context
        context
        ~event
        ~elapsed_ms:(elapsed_ms t)
        ~logical_seq
        ()
    in
    let decision =
      `Assoc (("routing_run_id", `String t.routing_run_id) :: fields_of decision)
      |> Keeper_runtime_manifest.with_clock_refs ~clock_refs
    in
    Keeper_runtime_manifest.make_for_context
      context
      ~event
      ~runtime_id
      ~logical_seq
      ?status
      ~decision
      ()
    |> append
  | None, (Some _ | None) | Some _, None -> ()
;;
