module Fiber = Eio.Fiber
module Promise = Eio.Promise

type 'a work = { ending : 'a Promise.t; mutable again : bool  (* For whoever asks next. *) }
type 'a t = { sw : Eio.Switch.t; is_final : 'a -> bool; all : (string, 'a work) Hashtbl.t }

let create ~sw ~is_final = { sw; is_final; all = Hashtbl.create 8 }

let begin_ jobs name act =
  let ending, tell = Promise.create () in
  let work = { ending; again = false } in
  Hashtbl.replace jobs.all name work;
  Fiber.fork_daemon ~sw:jobs.sw (fun () -> Promise.resolve tell (act ()); `Stop_daemon);
  work

let ask jobs name ~until act =
  let work = match Hashtbl.find_opt jobs.all name with
    | Some work when not work.again -> work
    | Some _ | None -> begin_ jobs name act in
  let ended = Fiber.first (fun () -> Some (Promise.await work.ending))
      (fun () -> Promise.await (Lazy.force until); None) in
  Option.iter (fun ending -> work.again <- not (jobs.is_final ending)) ended;
  ended

type 'a state =
  | Goes_on
  | Ended of 'a

let state jobs name =
  Option.map (fun work -> match Promise.peek work.ending with
      | Some ending -> Ended ending
      | None -> Goes_on) (Hashtbl.find_opt jobs.all name)

let is_final jobs ending = jobs.is_final ending
let forget jobs name = Hashtbl.remove jobs.all name
