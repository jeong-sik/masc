module Current = Keeper_memory_os_current_types

let changes_facts (effects : Librarian_effects.t) =
  not
    (List.is_empty effects.added
     && List.is_empty effects.touched
     && List.is_empty effects.removed)
;;

let source (cause : Librarian_log.cause) effects : Current.source option =
  match cause with
  | Adopt _ | Skip _ | Checkpoint _ -> None
  | Direct { trace; write; _ } ->
    let kind : Current.source_kind = match write with
      | Remember _ | Supersede _ -> Explicit_write
      | Retract _ -> Explicit_retract
    in
    Some {kind; trace_id = trace}
  | Read {trace; _} | Make_room {trace; _} | Molt_and_synthesize {trace; _} ->
    if changes_facts effects then Some {kind = Librarian; trace_id = trace} else None
;;
