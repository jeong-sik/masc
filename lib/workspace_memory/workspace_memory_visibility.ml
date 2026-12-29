let project decisions ~reads_keeper =
  fun owner ->
    match Hashtbl.find_opt decisions owner with
    | Some allowed -> allowed
    | None ->
      let allowed = reads_keeper owner in
      Hashtbl.add decisions owner allowed;
      allowed
;;

let for_projection ~reads_keeper = project (Hashtbl.create 16) ~reads_keeper

let with_confirmed_reader ~resolve read =
  let open Result.Syntax in
  let* reads_keeper = resolve () in
  let decisions = Hashtbl.create 16 in
  let result = read ~reads_keeper:(project decisions ~reads_keeper) in
  let* current = resolve () in
  if Hashtbl.fold (fun owner allowed same -> same && Bool.equal allowed (current owner)) decisions true
  then Ok result
  else Error "Workspace memory permissions changed during the read"
;;
