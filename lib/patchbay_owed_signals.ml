(* [Publishing] keeps two fibers from publishing one signal at once: the
   second leaves it to the first. The mutex guards the table alone, and
   nothing inside it waits. *)
type owing = Waiting | Publishing

type 'id t = {
  mutex : Stdlib.Mutex.t;
  compare : 'id -> 'id -> int;
  table : (string * 'id, owing) Hashtbl.t;
}

let create ~compare =
  { mutex = Stdlib.Mutex.create (); compare; table = Hashtbl.create 8 }

let note t ~masc_dir request_id =
  Stdlib.Mutex.protect t.mutex (fun () ->
      if not (Hashtbl.mem t.table (masc_dir, request_id)) then
        Hashtbl.replace t.table (masc_dir, request_id) Waiting)

let forget t ~masc_dir request_id =
  Stdlib.Mutex.protect t.mutex (fun () ->
      Hashtbl.remove t.table (masc_dir, request_id))

let listed t ~masc_dir =
  Stdlib.Mutex.protect t.mutex (fun () ->
      Hashtbl.fold
        (fun (dir, request_id) (_ : owing) ids ->
          if String.equal dir masc_dir then request_id :: ids else ids)
        t.table [])
  |> List.sort t.compare

type after_publish = Leaves | Stays

let publish_once t ~masc_dir ~request_id publish =
  let key = (masc_dir, request_id) in
  let claimed =
    Stdlib.Mutex.protect t.mutex (fun () ->
        match Hashtbl.find_opt t.table key with
        | Some Waiting ->
            Hashtbl.replace t.table key Publishing;
            true
        | Some Publishing | None -> false)
  in
  if not claimed then Ok ()
  else
    let release after =
      Stdlib.Mutex.protect t.mutex (fun () ->
          match after with
          | Leaves -> Hashtbl.remove t.table key
          | Stays ->
              (* A host that saw the receipt close meanwhile took it off. *)
              if Hashtbl.mem t.table key then Hashtbl.replace t.table key Waiting)
    in
    match publish () with
    | Ok () ->
        release Leaves;
        Ok ()
    | Error detail ->
        release Stays;
        Error detail
    | exception (Eio.Cancel.Cancelled _ as exn) ->
        release Stays;
        raise exn
    | exception exn ->
        release Stays;
        Error (Printexc.to_string exn)
