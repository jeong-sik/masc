type t = { offload : 'a. (unit -> 'a) -> 'a }

let in_place = { offload = (fun work -> work ()) }
