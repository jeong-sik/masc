(** QCheck property-based tests for Context.t.

    Verifies:
    - Copy independence
    - Serialization roundtrip *)

open Agent_core

(* ── Generators ────────────────────────────────────────── *)

let gen_key =
  QCheck.Gen.(
    let* len = int_range 1 20 in
    let* chars = list_size (return len) (char_range 'a' 'z') in
    return (String.init len (fun i -> List.nth chars i)))
;;

let gen_value =
  QCheck.Gen.(
    oneof
      [ map (fun s -> `String s) (string_size ~gen:(char_range 'a' 'z') (int_range 1 30))
      ; map (fun i -> `Int i) (int_range (-1000) 1000)
      ; return (`Bool true)
      ; return (`Bool false)
      ; return `Null
      ])
;;

let gen_kv_pair = QCheck.Gen.(pair gen_key gen_value)
let gen_kv_list = QCheck.Gen.(list_size (int_range 0 20) gen_kv_pair)

(* ── Property 1: Copy Independence ─────────────────────── *)

let test_copy_independence =
  QCheck.Test.make
    ~count:200
    ~name:"copy_independence"
    QCheck.(pair (make gen_kv_list) (make gen_kv_pair))
    (fun (initial_pairs, (new_key, new_value)) ->
       let ctx = Context.create_sync () in
       List.iter (fun (k, v) -> Context.set ctx k v) initial_pairs;
       let copy = Context.copy ctx in
       (* Mutate copy *)
       Context.set copy new_key new_value;
       Context.delete copy "nonexistent_sentinel";
       (* Original must be unaffected by copy mutation *)
       let orig_snapshot = Context.snapshot ctx in
       (* Original should have same keys as initial (modulo dedup by last write) *)
       let orig_keys = List.map fst orig_snapshot in
       let expected_keys =
         List.rev initial_pairs
         |> List.sort_uniq (fun (a, _) (b, _) -> String.compare a b)
         |> List.map fst
       in
       (* Key count should match: copy mutation must not affect original *)
       List.length orig_keys = List.length expected_keys)
;;

(* ── Property 2: Serialization Roundtrip ───────────────── *)

let test_json_roundtrip =
  QCheck.Test.make
    ~count:200
    ~name:"json_roundtrip"
    (QCheck.make gen_kv_list)
    (fun pairs ->
       let ctx = Context.create_sync () in
       List.iter (fun (k, v) -> Context.set ctx k v) pairs;
       let json = Context.to_json ctx in
       match Context.of_json json with
       | Error _ -> false
       | Ok restored ->
         let original_snapshot = Context.snapshot ctx in
         let restored_snapshot = Context.snapshot restored in
         original_snapshot = restored_snapshot)
;;

(* ── Runner ────────────────────────────────────────────── *)

let () =
  let suite =
    List.map
      QCheck_alcotest.to_alcotest
      [ test_copy_independence
      ; test_json_roundtrip
      ]
  in
  Alcotest.run "Context.t Properties" [ "qcheck", suite ]
;;
