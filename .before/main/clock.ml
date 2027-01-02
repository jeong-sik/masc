type t = { now : unit -> float; sleep : float -> unit }

let find clock ~every ~most look =
  let until = clock.now () +. most in
  let rec again () = match look () with
    | Some _ as found -> found
    | None when clock.now () >= until -> None
    | None -> clock.sleep every; again () in
  again ()

let until clock ~every ~most holds =
  Option.is_some (find clock ~every ~most (fun () -> if holds () then Some () else None))
