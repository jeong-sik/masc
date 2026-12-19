type 'a t = {
  equal : 'a -> 'a -> bool;
  mutable last : 'a option;
}

let create ~equal () = { equal; last = None }

type outcome =
  | Announced
  | Unchanged
  | Not_sent of exn

let offer t value ~announce =
  match t.last with
  | Some last when t.equal last value -> Unchanged
  | Some _ | None ->
    (match announce () with
     | Ok () ->
       t.last <- Some value;
       Announced
     | Error exn -> Not_sent exn)
