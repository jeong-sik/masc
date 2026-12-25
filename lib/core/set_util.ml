module StringSet = Set.Make (String)
module StringMap = Map.Make (String)

let mem_of_list names =
  let index = Hashtbl.create (List.length names) in
  List.iter (fun (name : string) -> Hashtbl.replace index name ()) names;
  Hashtbl.mem index
;;
