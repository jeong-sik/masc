(* #30673: the server's resident memory grew to tens of GB while its log said
   nothing. The server now writes one line about its own memory; these cases
   pin what the line says and that a value it could not read is written as
   unknown, never as 0. *)
open Alcotest

let bytes_per_mib = 1024 * 1024
let words_of_mib mib = mib * bytes_per_mib / (Sys.word_size / 8)

let gc ~heap_mib ~live_mib ~top_heap_mib ~major_collections ~compactions =
  { (Gc.quick_stat ()) with
    Gc.heap_words = words_of_mib heap_mib
  ; live_words = words_of_mib live_mib
  ; top_heap_words = words_of_mib top_heap_mib
  ; major_collections
  ; compactions
  }
;;

let measured bytes =
  Ok { Process_memory.resident_bytes = bytes; source = Process_memory.Mach_task_info }
;;

let some_gc = gc ~heap_mib:2048 ~live_mib:1500 ~top_heap_mib:7000 ~major_collections:853 ~compactions:0

let contains ~affix text =
  let affix_length = String.length affix in
  let rec from index =
    index + affix_length <= String.length text
    && (String.equal (String.sub text index affix_length) affix || from (index + 1))
  in
  from 0
;;

let test_the_line_puts_resident_memory_beside_the_heap_and_the_turns () =
  (* 3 GiB and half a MiB: sizes are whole MiB, rounded down. *)
  let resident = measured (Int64.add 3_221_225_472L 524_288L) in
  check string "the line"
    "process_memory: rss_mib=3072 heap_mib=2048 live_mib=1500 top_heap_mib=7000 \
     major_collections=853 compactions=0 keeper_turns=3 oldest_turn_s=301"
    (Server_memory_log.line
       ~resident
       ~gc:some_gc
       ~keeper_turns:(Server_memory_log.Turn_ages [ 12.4; 300.6; 45.0 ]))
;;

let test_no_running_turn_is_zero_turns () =
  let text =
    Server_memory_log.line
      ~resident:(measured 1_048_576L)
      ~gc:some_gc
      ~keeper_turns:(Server_memory_log.Turn_ages [])
  in
  check bool "zero turns" true (contains ~affix:"keeper_turns=0 oldest_turn_s=none" text)
;;

let test_an_unread_resident_size_is_unknown_not_zero () =
  let reason = "Mach task_info resident memory probe failed" in
  let text =
    Server_memory_log.line
      ~resident:(Error reason)
      ~gc:some_gc
      ~keeper_turns:(Server_memory_log.Turn_ages [])
  in
  check bool "rss is unknown" true (contains ~affix:"rss_mib=unknown " text);
  check bool "rss is not written as 0" false (contains ~affix:"rss_mib=0" text);
  check bool "the heap is still written" true (contains ~affix:"heap_mib=2048 " text);
  check bool "the probe's reason ends the line" true
    (String.ends_with ~suffix:(Printf.sprintf "rss_error=%S" reason) text)
;;

let test_uncounted_turns_are_unknown_not_zero () =
  let text =
    Server_memory_log.line
      ~resident:(measured 1_048_576L)
      ~gc:some_gc
      ~keeper_turns:Server_memory_log.Turns_unknown
  in
  check bool "turns are unknown" true
    (contains ~affix:"keeper_turns=unknown oldest_turn_s=unknown" text);
  check bool "turns are not written as 0" false (contains ~affix:"keeper_turns=0" text)
;;

(* No Keeper owner inventory is installed for a fresh directory, so its turns
   cannot be counted. *)
let test_a_base_path_without_owners_has_unknown_turns () =
  let base_path = Filename.temp_dir "masc-memory-log" "" in
  Fun.protect
    ~finally:(fun () -> try Unix.rmdir base_path with Unix.Unix_error _ -> ())
    (fun () ->
       match Server_memory_log.keeper_turns ~base_path ~now:0.0 with
       | Server_memory_log.Turns_unknown -> ()
       | Server_memory_log.Turn_ages ages ->
         failf "counted %d turns without an owner inventory" (List.length ages))
;;

(* The server runs on macOS and Linux, and the line is only worth having if
   the probe reads there. *)
let test_this_process_reads_its_resident_size () =
  match Process_memory.resident_set () with
  | Error reason -> failf "the resident size probe failed: %s" reason
  | Ok sample ->
    check bool "a running process has resident memory" true
      (Int64.compare sample.Process_memory.resident_bytes 0L > 0);
    check bool "the line carries the measured size" false
      (contains
         ~affix:"rss_mib=unknown"
         (Server_memory_log.line
            ~resident:(Ok sample)
            ~gc:(Gc.quick_stat ())
            ~keeper_turns:(Server_memory_log.Turn_ages [])))
;;

let () =
  run
    "Server_memory_log"
    [ ( "line"
      , [ test_case "the line puts resident memory beside the heap and the turns" `Quick
            test_the_line_puts_resident_memory_beside_the_heap_and_the_turns
        ; test_case "no running turn is zero turns" `Quick test_no_running_turn_is_zero_turns
        ; test_case "an unread resident size is unknown, not zero" `Quick
            test_an_unread_resident_size_is_unknown_not_zero
        ; test_case "uncounted turns are unknown, not zero" `Quick
            test_uncounted_turns_are_unknown_not_zero
        ] )
    ; ( "probes"
      , [ test_case "a base path without owners has unknown turns" `Quick
            test_a_base_path_without_owners_has_unknown_turns
        ; test_case "this process reads its resident size" `Quick
            test_this_process_reads_its_resident_size
        ] )
    ]
;;
