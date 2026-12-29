let for_projection ~reads_keeper =
  let decisions = Hashtbl.create 16 in
  fun owner ->
    match Hashtbl.find_opt decisions owner with
    | Some allowed -> allowed
    | None ->
      let allowed = reads_keeper owner in
      Hashtbl.add decisions owner allowed;
      allowed
;;
