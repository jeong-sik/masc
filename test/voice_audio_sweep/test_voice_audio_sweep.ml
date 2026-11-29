(* The audio cleanup keeps the audio directory within its cap. A file the
   cleanup cannot remove still holds its bytes. Taking them off the total
   anyway left the directory over the cap while the cleanup counted it as
   within, so the files that should have gone stayed. *)

module Voice_player = Masc.Voice_player

let cutoff = 100.
let cap = 500

let file path ~mtime ~size = { Voice_player.path; mtime; size }

(* Runs the sweep with a remover that refuses [unremovable], and returns the
   number removed and every path it was asked to remove, in order. *)
let sweep ~unremovable files =
  let asked = ref [] in
  let remove path =
    asked := path :: !asked;
    not (List.mem path unremovable)
  in
  let removed = Voice_player.sweep_audio_files ~cutoff ~max_size_bytes:cap ~remove files in
  removed, List.rev !asked

let check_sweep label ~removed ~asked (got_removed, got_asked) =
  Alcotest.(check int) (label ^ ": removed") removed got_removed;
  Alcotest.(check (list string)) (label ^ ": asked, oldest first") asked got_asked

(* An old file that stays holds 300 of the 500. The two younger files hold
   600 more, so both have to go to bring the directory back within the cap. *)
let test_an_old_file_that_stays_still_counts () =
  sweep ~unremovable:[ "old" ]
    [ file "young-b" ~mtime:300. ~size:300
    ; file "old" ~mtime:10. ~size:300
    ; file "young-a" ~mtime:200. ~size:300
    ]
  |> check_sweep "old file refuses" ~removed:2 ~asked:[ "old"; "young-a"; "young-b" ]

(* Three young files hold 900. The oldest refuses, so its 300 stay in the
   total and the next two go. *)
let test_a_young_file_that_stays_is_not_subtracted () =
  sweep ~unremovable:[ "a" ]
    [ file "a" ~mtime:200. ~size:300
    ; file "b" ~mtime:300. ~size:300
    ; file "c" ~mtime:400. ~size:300
    ]
  |> check_sweep "young file refuses" ~removed:2 ~asked:[ "a"; "b"; "c" ]

(* Two old files go. Their bytes leave the total, so the young file within
   the cap stays. *)
let test_old_files_that_go_leave_the_total () =
  sweep ~unremovable:[]
    [ file "old-a" ~mtime:10. ~size:400
    ; file "young" ~mtime:200. ~size:400
    ; file "old-b" ~mtime:20. ~size:400
    ]
  |> check_sweep "old files go" ~removed:2 ~asked:[ "old-a"; "old-b" ]

(* An old file that stays holds 600, past the cap of 500 on its own. No
   removal brings the total within the cap, so the young files stay. *)
let test_young_files_stay_when_stuck_bytes_pass_the_cap () =
  sweep ~unremovable:[ "old" ]
    [ file "old" ~mtime:10. ~size:600
    ; file "young-a" ~mtime:200. ~size:100
    ; file "young-b" ~mtime:300. ~size:100
    ]
  |> check_sweep "stuck past the cap" ~removed:0 ~asked:[ "old" ]

(* Stuck bytes equal to the cap can still be met: the young file goes. *)
let test_stuck_bytes_at_the_cap_still_remove_young_files () =
  sweep ~unremovable:[ "old" ]
    [ file "old" ~mtime:10. ~size:500; file "young" ~mtime:200. ~size:100 ]
  |> check_sweep "stuck at the cap" ~removed:1 ~asked:[ "old"; "young" ]

(* A file exactly at the cutoff is young: only the cap may take it. *)
let test_a_file_at_the_cutoff_is_young () =
  sweep ~unremovable:[] [ file "edge" ~mtime:cutoff ~size:100 ]
  |> check_sweep "at the cutoff" ~removed:0 ~asked:[]

(* The remover the cleanup uses. A file that is already gone counts as
   removed; a path it cannot unlink does not. *)
let test_the_remover_counts_a_missing_file_as_removed () =
  let dir = Filename.temp_dir "voice-audio-sweep-" "" in
  let present = Filename.concat dir "present.mp3" in
  Out_channel.with_open_bin present (fun channel -> Out_channel.output_string channel "x");
  Alcotest.(check bool) "a present file is removed" true
    (Voice_player.remove_audio_file present);
  Alcotest.(check bool) "and is gone" false (Sys.file_exists present);
  Alcotest.(check bool) "a missing file counts as removed" true
    (Voice_player.remove_audio_file present);
  let child = Filename.concat dir "child" in
  Sys.mkdir child 0o755;
  Alcotest.(check bool) "a directory is not removed" false
    (Voice_player.remove_audio_file child);
  Sys.rmdir child;
  Sys.rmdir dir

(* Within the cap and younger than the cutoff, nothing is touched. *)
let test_within_the_cap_nothing_is_removed () =
  sweep ~unremovable:[]
    [ file "a" ~mtime:200. ~size:200; file "b" ~mtime:300. ~size:300 ]
  |> check_sweep "within the cap" ~removed:0 ~asked:[]

let () =
  Alcotest.run "voice_audio_sweep"
    [ ( "size cap"
      , [ Alcotest.test_case "an old file that stays still counts" `Quick
            test_an_old_file_that_stays_still_counts
        ; Alcotest.test_case "a young file that stays is not subtracted" `Quick
            test_a_young_file_that_stays_is_not_subtracted
        ; Alcotest.test_case "within the cap nothing is removed" `Quick
            test_within_the_cap_nothing_is_removed
        ; Alcotest.test_case "old files that go leave the total" `Quick
            test_old_files_that_go_leave_the_total
        ; Alcotest.test_case "young files stay when stuck bytes pass the cap" `Quick
            test_young_files_stay_when_stuck_bytes_pass_the_cap
        ; Alcotest.test_case "stuck bytes at the cap still remove young files" `Quick
            test_stuck_bytes_at_the_cap_still_remove_young_files
        ; Alcotest.test_case "a file at the cutoff is young" `Quick
            test_a_file_at_the_cutoff_is_young
        ; Alcotest.test_case "the remover counts a missing file as removed" `Quick
            test_the_remover_counts_a_missing_file_as_removed
        ] )
    ]
