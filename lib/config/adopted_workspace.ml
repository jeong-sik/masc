let adopted : string option Atomic.t = Atomic.make None

let root () =
  match Atomic.get adopted with
  | None -> None
  | Some raw ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then None else Some trimmed

let adopt root = Atomic.set adopted (Some root)

let with_adopted root f =
  let previous = Atomic.get adopted in
  Atomic.set adopted root;
  Fun.protect ~finally:(fun () -> Atomic.set adopted previous) f
