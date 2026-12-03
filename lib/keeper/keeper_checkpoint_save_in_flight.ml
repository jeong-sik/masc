module String_map = Map.Make (String)

(* Resolved canonical path ([Keeper_checkpoint_store_summary.summary_key],
   [<session root>/<trace>/<trace>.json]) to the number of saves writing it.
   An immutable map swapped by compare-and-set: saves run on Eio fibers and
   pool domains, and no lock is held across their encoding or disk I/O. *)
let saving : int String_map.t Atomic.t = Atomic.make String_map.empty

let rec update f =
  let current = Atomic.get saving in
  if not (Atomic.compare_and_set saving current (f current)) then update f
;;

let with_save ~canonical_path f =
  match Keeper_checkpoint_store_summary.summary_key canonical_path with
  | None -> f ()
  | Some key ->
    update (fun saves ->
      String_map.add key (1 + Option.value ~default:0 (String_map.find_opt key saves)) saves);
    Fun.protect
      ~finally:(fun () ->
        update (fun saves ->
          match String_map.find_opt key saves with
          | None | Some 1 -> String_map.remove key saves
          | Some count -> String_map.add key (count - 1) saves))
      f
;;

let session_has_save ~session_id =
  String_map.exists
    (fun key (_ : int) -> String.equal (Filename.basename (Filename.dirname key)) session_id)
    (Atomic.get saving)
;;
