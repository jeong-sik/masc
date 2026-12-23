(* The standalone Python worker has no OCaml runtime. Materialize the
   complete finite decision, with the same wire names as native workers. *)
module Wire = Lane_action_wire

let transfer_name = function
  | Wire.Not_attempted -> "not_attempted"
  | Wire.Started -> "started"
  | Wire.Completed -> "completed"

let row transfer =
  let status has_result =
    Wire.status_json (Lane_action_laws.worker_status transfer has_result) in
  transfer_name transfer,
  `Assoc [ "with_result", status true; "without_result", status false ]

let () =
  `Assoc [ "widest_host_id", `Int Lane_worker_reply.widest_host_id;
           "outcomes", `Assoc (List.map row Wire.all_of_transfer) ]
  |> Yojson.Safe.pretty_to_string |> print_endline
