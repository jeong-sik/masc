type holder = { mutable names : string list }

(* Guards [counts] and the names of every holder. Never held across Docker
   I/O. *)
let registry = Stdlib.Mutex.create ()
let counts : (string, int) Hashtbl.t = Hashtbl.create 0

let holder () = { names = [] }

let count name = Option.value (Hashtbl.find_opt counts name) ~default:0

let hold holder name =
  Stdlib.Mutex.protect registry (fun () ->
    if not (List.exists (String.equal name) holder.names)
    then (
      holder.names <- name :: holder.names;
      Hashtbl.replace counts name (count name + 1)))
;;

let release holder =
  Stdlib.Mutex.protect registry (fun () ->
    List.iter
      (fun name ->
         match count name with
         | 0 | 1 -> Hashtbl.remove counts name
         | held -> Hashtbl.replace counts name (held - 1))
      holder.names;
    holder.names <- [])
;;

let is_held name = Stdlib.Mutex.protect registry (fun () -> Hashtbl.mem counts name)
