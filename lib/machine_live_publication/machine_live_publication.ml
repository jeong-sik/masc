type 'mark t = No_screen | Stable of 'mark | Running of 'mark

let map f = function
  | No_screen -> No_screen
  | Stable mark -> Stable (f mark)
  | Running mark -> Running (f mark)

type change_mark = { count : int; incarnation : string }

type changes = { mutable raised : int; published : change_mark t Atomic.t }

let changes () = { raised = 0; published = Atomic.make No_screen }
let count changes = changes.raised
let mark changes ~incarnation = { count = changes.raised; incarnation }
let current changes = Atomic.get changes.published

let publish changes ~incarnation make =
  Atomic.set changes.published
    (match incarnation with
     | None -> No_screen
     | Some incarnation -> make (mark changes ~incarnation))

let publish_running changes ~incarnation = publish changes ~incarnation (fun mark -> Running mark)
let publish_stable changes ~incarnation = publish changes ~incarnation (fun mark -> Stable mark)

let publish_change changes ~incarnation =
  changes.raised <- changes.raised + 1;
  publish_stable changes ~incarnation
