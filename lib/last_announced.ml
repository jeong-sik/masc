type 'a t = {
  equal : 'a -> 'a -> bool;
  mutable last : 'a option;
}

let create ~equal () = { equal; last = None }

type outcome =
  | Announced
  | Unchanged
  | Not_sent of exn

let offer t value ~publish ~announce =
  let changed =
    match t.last with
    | Some last -> not (t.equal last value)
    | None -> true
  in
  (* Readers may read the value from the moment [publish] starts, so no value
     is the last one until its notice goes out. A [publish] or an [announce]
     that raises leaves it so, and the next offer announces. *)
  if changed then t.last <- None;
  publish ();
  if not changed
  then Unchanged
  else (
    match announce () with
    | Ok () ->
      t.last <- Some value;
      Announced
    | Error exn -> Not_sent exn)
