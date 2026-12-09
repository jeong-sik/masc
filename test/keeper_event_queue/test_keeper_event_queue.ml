open Keeper_event_queue

(* The typed [payload] defaults to [Bootstrap] since these ordering tests do
   not need a domain payload. *)
let make_stim ?(urgency = Normal) ?(arrived_at = 0.0) ?(payload = Bootstrap) post_id =
  { post_id; urgency; arrived_at; payload }

let rec check_dequeue_order expected queue =
  assert (length queue = List.length expected);
  match expected, dequeue queue with
  | [], None -> assert (is_empty queue)
  | next :: remaining, Some (actual, rest) ->
      assert (not (is_empty queue));
      assert (String.equal actual.post_id next.post_id);
      assert (actual.urgency = next.urgency);
      check_dequeue_order remaining rest
  | [], Some _ | _ :: _, None -> assert false

let test_fifo_across_snapshot () =
  let first = make_stim "first" in
  let following = List.init 9 (fun i -> make_stim (string_of_int i)) in
  let singleton = enqueue empty first in
  check_dequeue_order [] empty;
  check_dequeue_order [ first ] singleton;
  let queue = List.fold_left enqueue singleton following in
  check_dequeue_order (first :: following) queue;
  let _, pending = Option.get (dequeue queue) in
  let last = make_stim "last" in
  let mixed = enqueue pending last in
  let expected = following @ [ last ] in
  check_dequeue_order expected mixed;
  match queue_of_yojson (queue_to_yojson mixed) with
  | Ok restored -> check_dequeue_order expected restored
  | Error detail -> failwith detail

let test_stable_urgency_order () =
  let normal = make_stim "normal" and normal2 = make_stim "normal-2" in
  let low = make_stim ~urgency:Low "low" and low2 = make_stim ~urgency:Low "low-2" in
  let immediate = make_stim ~urgency:Immediate "now" in
  let immediate2 = make_stim ~urgency:Immediate "now-2" in
  let queue =
    List.fold_left enqueue empty [ low; normal; immediate; low2; immediate2; normal2 ]
  in
  check_dequeue_order [ immediate; immediate2; normal; normal2; low; low2 ]
    (sort_by_urgency queue)

let test_typed_payload_surface () =
  let board =
    make_stim
      ~payload:
        (Board_signal
           { kind = Comment_added { comment_id = "c-one"; parent_id = None }
           ; author = "alice"
           ; title = "t"
           ; content = "c"
           ; hearth = None
           ; updated_at = None
           ; audience = Keeper_event_queue.Audience_thread_participants
           })
      "p9"
  in
  assert (String.equal (payload_kind_label board.payload) "board_signal")

let test_durable_comment_identity () =
  let module Persistence = Keeper_event_queue_persistence in
  let rec remove_tree path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
  in
  let base_path = Filename.temp_dir "queued-comment-identity" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    let board comment_id parent_id =
      { kind = Comment_added { comment_id; parent_id }; author = "alice";
        title = "thread"; content = "identical body"; hearth = None; updated_at = Some 1.0;
        audience = Keeper_event_queue.Audience_thread_participants }
    in
    let first = make_stim ~payload:(Board_signal (board "c-first" None)) "post" in
    let second = make_stim ~payload:(Board_signal (board "c-second" None)) "post" in
    let attention = make_stim ~payload:(Board_attention
      {candidate_id = "candidate"; signal = board "c-third" (Some "c-first");
       admission = Judged_relevant}) "post" in
    assert (not (stimulus_identity_equal first second));
    let persist source =
      match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:"reader" source with
      | Ok result -> result | Error detail -> failwith detail in
    List.iter (fun source -> assert (persist source = Persistence.Enqueued)) [first; second; attention];
    assert (persist first = Persistence.Already_present);
    let loaded = match Persistence.load_result ~base_path ~keeper_name:"reader" with
      | Ok queue -> queue | Error detail -> failwith detail in
    let rec drain queue = match dequeue queue with
      | None -> [] | Some (source, rest) -> source :: drain rest in
    assert (drain loaded = [first; second; attention]);
    let payload_json = match stimulus_to_yojson second with
      | `Assoc fields -> List.assoc "payload" fields | _ -> assert false in
    let malformed mutate =
      let json = match stimulus_to_yojson second, payload_json with
        | `Assoc fields, `Assoc payload ->
          `Assoc (List.map (fun (key, value) ->
            key, if key = "payload" then `Assoc (mutate payload) else value) fields)
        | _ -> assert false in
      assert (Result.is_error (stimulus_of_yojson json))
    in
    malformed (List.remove_assoc "comment_id");
    malformed (List.remove_assoc "parent_id");
    malformed (fun fields -> ("comment_id", `String "") :: List.remove_assoc "comment_id" fields);
    malformed (fun fields -> ("parent_id", `String " ") :: List.remove_assoc "parent_id" fields);
    malformed (fun fields -> ("comment_id", `String "duplicate") :: fields))

let test_durable_post_edit_identity () =
  let module Persistence = Keeper_event_queue_persistence in
  let rec remove_tree path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path in
  let base_path = Filename.temp_dir "queued-post-edit" "" in
  Fun.protect ~finally:(fun () -> remove_tree base_path) (fun () ->
    let board content_updated_at =
      {kind=Post_updated {content_updated_at}; author="alice"; title="post";
       content="edited body"; hearth=None; updated_at=Some 99.;
       audience=Keeper_event_queue.Audience_discoverable} in
    let first = make_stim ~payload:(Board_signal (board 1.)) "post" in
    let second = make_stim ~payload:(Board_signal (board 2.)) "post" in
    let replay = make_stim ~payload:(Board_signal
      {(board 1.) with updated_at=Some 100.; title="later presentation"}) "post" in
    let attention time = make_stim ~payload:(Board_attention
      {candidate_id="candidate"; signal=board time; admission=Judged_relevant}) "post" in
    let persist source = match Persistence.enqueue_stimulus_if_absent_result
      ~base_path ~keeper_name:"reader" source with
      | Ok result -> result | Error detail -> failwith detail in
    List.iter (fun source -> assert (persist source = Persistence.Enqueued))
      [first; second; attention 1.; attention 2.];
    assert (persist replay = Persistence.Already_present);
    assert (persist (attention 1.) = Persistence.Already_present);
    let loaded = match Persistence.load_result ~base_path ~keeper_name:"reader" with
      | Ok queue -> queue | Error detail -> failwith detail in
    assert (to_list loaded = [first; second; attention 1.; attention 2.]);
    List.iter (fun source ->
      assert (stimulus_of_yojson (stimulus_to_yojson source) = Ok source);
      let invalid mutate =
        let json = match stimulus_to_yojson source with
          | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
              key, if key = "payload" then (match value with
                | `Assoc payload -> `Assoc (mutate payload) | _ -> assert false)
              else value) fields)
          | _ -> assert false in
        assert (Result.is_error (stimulus_of_yojson json)) in
      invalid (List.remove_assoc "content_updated_at");
      List.iter (fun value -> invalid (fun fields ->
        ("content_updated_at", value) :: List.remove_assoc "content_updated_at" fields))
        [`Null; `String "1"; `Float nan; `Float infinity; `Float neg_infinity];
      invalid (fun fields -> ("content_updated_at", `Float 1.) :: fields);
      invalid (fun fields -> ("extra", `Bool true) :: fields)) [first; attention 1.])

let () =
  test_fifo_across_snapshot ();
  test_stable_urgency_order ();
  test_typed_payload_surface ();
  test_durable_comment_identity ();
  test_durable_post_edit_identity ();
  print_endline "Keeper_event_queue: all tests passed"
