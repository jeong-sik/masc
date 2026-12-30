(* Less than no time unused: a file written a moment ago is old enough too. *)
let scan ~base_path ~scope =
  Tool_blob_sweep.scan ~unused_seconds:Float.neg_infinity ~base_path ~scope
;;

let scanned ~base_path ~scope =
  match scan ~base_path ~scope with
  | Ok scanned -> scanned
  | Error error -> Alcotest.failf "scan failed: %s" (Tool_blob_sweep.error_to_string error)
;;

let scan_ok ~base_path ~scope = fst (scanned ~base_path ~scope)

let sweep_ok ~base_path ~scope =
  let report, unused = scanned ~base_path ~scope in
  let deletion =
    Seq.fold_left
      (fun total part -> Tool_blob_sweep.add_deletion total (part ()))
      Tool_blob_sweep.nothing_deleted
      (Tool_blob_sweep.delete unused)
  in
  if deletion.Tool_blob_sweep.failures > 0
  then Alcotest.failf "deletion failed: %s" (Tool_blob_sweep.deletion_to_string deletion);
  report, deletion
;;
