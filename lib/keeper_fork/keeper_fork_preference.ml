type t = { mutable holder : string option }
type duration = int
type allowance = int
type check =
  { elapsed : unit -> duration
  ; release : unit -> unit
  }

let create () = {holder=None}
let preferred t = t.holder
let elapsed check = check.elapsed ()
let release check = check.release ()

(* The interval controls only admission fairness. A displaced question
   needs a fresh read. We never reuse its answer to meet a deadline. *)
let interval_ns = 100_000_000L
let seconds ticks = float_of_int ticks *. (Int64.to_float interval_ns /. 1e9)

let ticks ns =
  (* The elapsed value is unsigned. Leave room for the extracted
     successor even on a platform with a smaller OCaml integer. *)
  let whole = Int64.unsigned_div ns interval_ns in
  Int64.to_int (Int64.min whole (Int64.of_int (max_int - 1)))
;;

let extend prior observed =
  Keeper_fork_laws.next_grace (Option.value ~default:0 prior) observed
;;

let begin_check t ~sw ~sleep ~monotonic_ns ~signal ~id prior =
  let start = monotonic_ns () in
  let measured () = ticks (Int64.sub (monotonic_ns ()) start) in
  match t.holder,prior with
  | None,Some delay ->
    let finished, resolve = Eio.Promise.create () in
    let expired = ref false in
    let drop () = t.holder <- None; signal () in
    t.holder <- Some id;
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Fiber.first
        (fun () ->
           sleep (seconds delay);
           (* An older timer cannot release a later ticket. *)
           if Eio.Promise.try_resolve resolve () then (
             expired := true;
             drop ()))
        (fun () -> Eio.Promise.await finished));
    let release () = if Eio.Promise.try_resolve resolve () then drop () in
    let elapsed () = if !expired then max delay (measured ()) else measured () in
    {elapsed;release}
  | (None | Some _), (None | Some _) ->
    {elapsed=measured;release=Fun.id}
;;
