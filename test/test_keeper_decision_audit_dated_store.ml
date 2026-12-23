(** The decision-audit flush must land in the day file that reads this store.

    [.masc/decision_audit/<keeper>/YYYY-MM/DD.jsonl] is pruned by
    [Server_runtime_startup_maintenance.prune_shared_jsonl_stores], which
    resolves its cutoff through {!Dated_jsonl}. While the flush picked the day
    from a different calendar than the store does, a directory name denoted one
    day to the writer and another to the pruner: 39% of the 104803 records in
    the live store sat under a name that was not their own UTC day.

    The assertion is direct rather than a spelling check — a probe appended
    through {!Dated_jsonl} at the same base directory must land in the file the
    flush already wrote. A writer on a different calendar fails this within the
    UTC offset of midnight; a writer that agrees passes at every instant. *)

open Alcotest
module Audit = Masc.Keeper_decision_audit

let rec rm_rf path =
  match Sys.is_directory path with
  | true ->
    Array.iter (fun entry -> rm_rf (Filename.concat path entry)) (Sys.readdir path);
    Unix.rmdir path
  | false -> Sys.remove path
  | exception Sys_error _ -> ()
;;

(* [Dated_jsonl] guards each base_dir with an [Eio.Mutex], so these run inside
   an Eio context — the same one the heartbeat flush call site provides. *)
let with_base prefix body =
  Eio_main.run
  @@ fun _env ->
  let base_path = Filename.temp_dir prefix "" in
  Fun.protect ~finally:(fun () -> rm_rf base_path) (fun () -> body base_path)
;;

let record ~keeper_name ~wall_clock =
  Audit.make
    ~cycle_id:"cycle-1"
    ~keeper_name
    ~turn_verdict:
      (Masc.Keeper_world_observation.Run { reasons = Never_started, [] })
    ~wall_clock
    ()
;;

let audit_location ~base_path ~keeper_name =
  Dated_jsonl.Store.(decision_audit (root_of_base_path ~base_path)) ~keeper_dirname:keeper_name
;;

let audit_base_dir ~base_path ~keeper_name =
  Dated_jsonl.Store.dir (audit_location ~base_path ~keeper_name)
;;

(* Every [YYYY-MM/DD.jsonl] below the store root, as a month/day pair. *)
let day_files base_dir =
  match Sys.is_directory base_dir with
  | false | (exception Sys_error _) -> []
  | true ->
    Sys.readdir base_dir
    |> Array.to_list
    |> List.concat_map (fun month ->
      let month_dir = Filename.concat base_dir month in
      match Sys.is_directory month_dir with
      | false | (exception Sys_error _) -> []
      | true ->
        Sys.readdir month_dir
        |> Array.to_list
        |> List.map (fun day -> Filename.concat month day))
    |> List.sort String.compare
;;

let test_flush_lands_where_the_store_reads () =
  with_base "decision-audit-dated" @@ fun base_path ->
  let keeper_name = "decision-audit-day-file" in
  (* flush_batch_size is 10, so 12 appends trip the batch condition instead of
     waiting out the 60s interval. *)
  for i = 1 to 12 do
    Audit.append ~keeper_name (record ~keeper_name ~wall_clock:(float_of_int i))
  done;
  Audit.flush_if_needed ~base_path ~keeper_name;
  let base_dir = audit_base_dir ~base_path ~keeper_name in
  let after_flush = day_files base_dir in
  check int "the flush wrote exactly one day file" 1 (List.length after_flush);
  let store = Dated_jsonl.open_store (audit_location ~base_path ~keeper_name) in
  Dated_jsonl.append store (`Assoc [ "probe", `Bool true ]);
  check
    (list string)
    "the store appends into the file the flush already wrote"
    after_flush
    (day_files base_dir)
;;

(* The flush is the only writer, so the records it emits must be readable back
   through the store rather than merely present as bytes. *)
let test_flushed_records_are_store_readable () =
  with_base "decision-audit-readback" @@ fun base_path ->
  let keeper_name = "decision-audit-readback" in
  for i = 1 to 12 do
    Audit.append ~keeper_name (record ~keeper_name ~wall_clock:(float_of_int i))
  done;
  Audit.flush_if_needed ~base_path ~keeper_name;
  let store = Dated_jsonl.open_store (audit_location ~base_path ~keeper_name) in
  check int "every buffered record is readable back" 12
    (List.length (Dated_jsonl.read_recent store 100))
;;

(* Appends that land while a flush batch is yielding through
   [Dated_jsonl.append] must keep their unflushed count: the flush tail
   accounting subtracts only the records that reached the store. The previous
   clobber-to-zero flush marked such a record flushed without writing it, so
   it only resurfaced (or was silently lost) at ring overflow. *)
let test_appends_during_a_flush_batch_stay_unflushed () =
  with_base "decision-audit-race" @@ fun base_path ->
  let keeper_name = "decision-audit-race" in
  (* Pre-open the store so the flush below takes the cached [store_for] path
     and its first suspension points are the yielding writes. *)
  let _warm = Dated_jsonl.open_store (audit_location ~base_path ~keeper_name) in
  for i = 1 to 12 do
    Audit.append ~keeper_name (record ~keeper_name ~wall_clock:(float_of_int i))
  done;
  Eio.Switch.run @@ fun sw ->
  Eio.Fiber.fork ~sw (fun () ->
      (* parks at the yields, resumes inside the flush's yielding writes *)
      Eio.Fiber.yield ();
      Eio.Fiber.yield ();
      Audit.append ~keeper_name (record ~keeper_name ~wall_clock:13.0));
  Audit.flush_if_needed ~base_path ~keeper_name;
  for i = 14 to 22 do
    Audit.append ~keeper_name (record ~keeper_name ~wall_clock:(float_of_int i))
  done;
  (* the surviving concurrent record plus nine fresh appends trip the batch
     condition again *)
  Audit.flush_if_needed ~base_path ~keeper_name;
  let store = Dated_jsonl.open_store (audit_location ~base_path ~keeper_name) in
  let read_back = Dated_jsonl.read_recent store 22 in
  check int
    "every appended record is readable back, including the one appended \
     during the flush"
    22
    (List.length read_back);
  check bool
    "the record appended during the flush is in the store"
    true
    (List.exists
       (function
         | `Assoc fields ->
           List.exists
             (fun (key, value) ->
               String.equal key "wall_clock"
               &&
               match value with
               | `Float f -> Float.equal f 13.0
               | _ -> false)
             fields
         | _ -> false)
       read_back)
;;

let () =
  run
    "Keeper decision audit dated store"
    [ ( "layout"
      , [ test_case
            "flush and store agree on the day file"
            `Quick
            test_flush_lands_where_the_store_reads
        ; test_case
            "flushed records read back through the store"
            `Quick
            test_flushed_records_are_store_readable
        ; test_case
            "appends during a flush batch stay unflushed"
            `Quick
            test_appends_during_a_flush_batch_stay_unflushed
        ] )
    ]
;;
