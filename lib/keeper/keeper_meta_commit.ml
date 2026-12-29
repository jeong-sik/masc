type store =
  { replace : Keeper_meta_contract.keeper_meta -> (unit, string) result
  ; remove : Keeper_meta_contract.keeper_meta -> (unit, string) result
  }

(* The first fault is otherwise visible only as [store_unavailable = true] in
   the projection; the detail resurfaces later as a rejected meta commit and
   reads as if that commit were the cause. Log the onset once, at the source. *)
(* The memory health row measures the Librarian gap on the meta's trace and
   has none to measure without a meta. *)
let memory_health_moved impact ~base_path ~keeper_name =
  Keeper_memory_health_input.written impact
    ~keepers_dir:(Common.keepers_runtime_dir_of_base ~base_path)
    ~keeper_id:keeper_name
;;

(* The stored metas name the Keepers that the runtime document lists
   ([Keeper_meta_store.persisted_keeper_names_result]). An Owner writes and
   removes its Keeper's meta; the only other change is moving an unreadable
   meta aside, which announces itself. A write that creates or removes the
   meta changes that list. *)
let creates_or_removes_meta = function
  | Keeper_owner_reducer.Create_snapshot _ | Keeper_owner_reducer.Remove_snapshot _ -> true
  | Keeper_owner_reducer.No_persistence | Keeper_owner_reducer.Replace_snapshot _ -> false
;;

let commit ~on_uncertain store transition =
  let attempt write =
    match write () with
    | result -> result
    | exception exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      (* A write or unlink can have taken effect before it raises. The
         observation is advisory; it must not replace that exception. *)
      (try on_uncertain () with _ -> ());
      Printexc.raise_with_backtrace exn backtrace
  in
  match transition.Keeper_owner_reducer.persistence with
  | Keeper_owner_reducer.No_persistence -> Ok transition.state
  | Create_snapshot meta | Replace_snapshot meta ->
    (match attempt (fun () -> store.replace meta) with
     | Ok () -> Ok transition.state
     | Error detail -> Error (Keeper_owner_error.Store_unavailable detail))
  | Remove_snapshot meta ->
    (match attempt (fun () -> store.remove meta) with
     | Ok () -> Ok transition.state
     | Error detail -> Error (Keeper_owner_error.Store_unavailable detail))
;;

(* A write that raised may have taken effect, so its readers are told as if
   it had. [unsettled] is set before anyone is told: a reader woken by the
   announcement must already find that the projection no longer stands for
   the file. *)
let observe_uncertain_write ~unsettled ~base_path ~keeper_name ~moves_roster () =
  Atomic.set unsettled true;
  Keeper_row_broadcast.changed ~keeper_name;
  if moves_roster then Keeper_row_broadcast.roster_changed ();
  memory_health_moved Inventory ~base_path ~keeper_name
;;
