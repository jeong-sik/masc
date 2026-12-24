let process_resume_nonce =
  let pid = Unix.getpid () in
  let ms = Int64.of_float (Unix.gettimeofday () *. 1000.0) in
  Printf.sprintf "%d-%Lx" pid ms

let resume_op_id_for ~keeper m =
  List.find_map
    (fun (k, op_id, _seq) -> if String.equal k keeper then Some op_id else None)
    m.Model.keeper_resume_op_ids

let get_or_create_resume_op_id ~keeper m =
  match resume_op_id_for ~keeper m with
  | Some op_id -> (op_id, m)
  | None ->
      let minted_seq, m1 = Model.next_keeper_lifecycle_seq m in
      let op_id =
        Printf.sprintf "tui-resume-%s-%d" process_resume_nonce minted_seq
      in
      let keeper_resume_op_ids =
        (keeper, op_id, minted_seq) :: m1.Model.keeper_resume_op_ids
      in
      (op_id, { m1 with Model.keeper_resume_op_ids })

let clear_resume_op_id ~keeper ~operator_operation_id m =
  let keeper_resume_op_ids =
    List.filter
      (fun (k, id, _seq) ->
        not (String.equal k keeper && String.equal id operator_operation_id))
      m.Model.keeper_resume_op_ids
  in
  { m with Model.keeper_resume_op_ids }

let clear_resume_op_ids_for_keeper ~keeper ~before_seq m =
  let keeper_resume_op_ids =
    List.filter
      (fun (k, _id, minted_seq) ->
        not (String.equal k keeper && minted_seq < before_seq))
      m.Model.keeper_resume_op_ids
  in
  { m with Model.keeper_resume_op_ids }
