open Alcotest
open Masc

(* Each case subscribes, writes, and reads back who was told, in order. *)
let with_heard f =
  let heard = ref [] in
  let remove =
    Keeper_wake_flag.subscribe (fun ~base_path ~keeper ->
        heard := (base_path, keeper) :: !heard)
  in
  Fun.protect ~finally:remove (fun () -> f (fun () -> List.rev !heard))

let flag () = Keeper_wake_flag.create ~base_path:"/ws" ~keeper:"piano"
let owner = ("/ws", "piano")
let told = list (pair string string)

let test_a_change_is_told_once () =
  with_heard (fun heard ->
      let flag = flag () in
      check bool "a new flag is lowered" false (Keeper_wake_flag.get flag);
      Keeper_wake_flag.set flag true;
      Keeper_wake_flag.set flag true;
      check bool "raised" true (Keeper_wake_flag.get flag);
      check told "raising it again tells nobody" [ owner ] (heard ());
      Keeper_wake_flag.set flag false;
      check told "lowering it tells" [ owner; owner ] (heard ()))

let test_take_tells_only_when_it_lowers () =
  with_heard (fun heard ->
      let flag = flag () in
      check bool "a lowered flag is not taken" false (Keeper_wake_flag.take flag);
      check told "nothing changed" [] (heard ());
      Keeper_wake_flag.set flag true;
      check bool "a raised flag is taken" true (Keeper_wake_flag.take flag);
      check bool "taking lowers it" false (Keeper_wake_flag.get flag);
      check told "raise and take" [ owner; owner ] (heard ()))

let test_a_removed_subscriber_is_not_told () =
  let heard = ref 0 in
  let remove = Keeper_wake_flag.subscribe (fun ~base_path:_ ~keeper:_ -> incr heard) in
  let flag = flag () in
  Keeper_wake_flag.set flag true;
  remove ();
  remove ();
  Keeper_wake_flag.set flag false;
  check int "told before the removal only" 1 !heard

(* The newest subscriber is told first, so the raising one subscribes last
   and raises before the other is told. *)
let test_a_raising_subscriber_does_not_stop_the_write () =
  with_heard (fun heard ->
      let remove_raising =
        Keeper_wake_flag.subscribe (fun ~base_path:_ ~keeper:_ -> failwith "boom")
      in
      Fun.protect ~finally:remove_raising (fun () ->
          let last_logged = (Log.Ring.bounds ()).total - 1 in
          let flag = flag () in
          Keeper_wake_flag.set flag true;
          check bool "the write holds" true (Keeper_wake_flag.get flag);
          check told "the subscriber told after the raise" [ owner ] (heard ());
          check bool "the log says what was raised, and for which Keeper" true
            (List.exists
               (fun (entry : Log.Ring.entry) ->
                 entry.keeper_name = Some "piano"
                 && String_util.contains_substring entry.message "boom")
               (Log.Ring.recent ~since_seq:last_logged ()))))

let () =
  run "keeper_wake_flag"
    [
      ( "writes",
        [
          test_case "a change is told once" `Quick test_a_change_is_told_once;
          test_case "take tells only when it lowers" `Quick
            test_take_tells_only_when_it_lowers;
          test_case "a removed subscriber is not told" `Quick
            test_a_removed_subscriber_is_not_told;
          test_case "a raising subscriber does not stop the write" `Quick
            test_a_raising_subscriber_does_not_stop_the_write;
        ] );
    ]
