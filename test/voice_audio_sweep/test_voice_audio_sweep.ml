(* The heartbeat's audio cleanup keeps the audio directory within its cap. A
   file the cleanup cannot remove still holds its bytes. Taking them off the
   total anyway left the directory over the cap while the cleanup counted it
   as within, so the files that should have gone stayed. *)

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
        ] )
    ]
