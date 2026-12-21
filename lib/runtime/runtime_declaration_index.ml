type 'a t =
  { rows : 'a list
  ; by_key : (string, 'a) Hashtbl.t
  }

let make ~key rows =
  let by_key = Hashtbl.create (List.length rows) in
  (* Hashtbl returns newer additions first. Install the earliest row
     last so both find and find_all preserve the input's order. *)
  List.iter (fun row -> Hashtbl.add by_key (key row) row) (List.rev rows);
  { rows; by_key }
;;

let rows t = t.rows
let find t name = Hashtbl.find_opt t.by_key name
let matching t name = Hashtbl.find_all t.by_key name
