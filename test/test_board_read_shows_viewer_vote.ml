(** A board read carries the reading agent's own vote.

    [masc_board_comment_vote] answers a same-direction revote with
    "Already voted (idempotent)", but that answer lives in the turn that made
    it. The next turn re-reads the board, and the listing showed only the
    tallies — no trace of the reader's own vote — so the reader decided to
    vote again. Live tool-call logs (2026-08-28) carry the cost: one keeper
    received "Already voted" 131 times in a day across 66 turns, on comments
    it had already voted for (task-839). The marker puts the durable fact
    where the next decision reads. *)

open Masc
module F = Board_tool_format

let comment ~id ~author ~content : Board.comment =
  { id = Board.Comment_id.of_string id |> Result.get_ok
  ; post_id =
      Board.Post_id.of_string "p-0123456789abcdef0123456789abcdef" |> Result.get_ok
  ; parent_id = None
  ; author = Board.Agent_id.of_string author |> Result.get_ok
  ; content
  ; audience = None
  ; created_at = 0.
  ; expires_at = 0.
  ; votes_up = 1
  ; votes_down = 0
  ; attachment_ids = []
  }
;;

let post ~id ~author : Board.post =
  { id = Board.Post_id.of_string id |> Result.get_ok
  ; author = Board.Agent_id.of_string author |> Result.get_ok
  ; title = "title"
  ; body = "body"
  ; post_kind = Board.Automation_post
  ; meta_json = None
  ; visibility = Board.Public
  ; audience = None
  ; created_at = 0.
  ; content_updated_at = 0.
  ; author_change_id = None
  ; direct_submission = None
  ; updated_at = 0.
  ; expires_at = 0.
  ; votes_up = 2
  ; votes_down = 0
  ; reply_count = 0
  ; pinned = false
  ; hearth = None
  ; thread_id = None
  ; origin = None
  ; closed = None
  ; attachment_ids = []
  }
;;

let contains ~needle haystack =
  let nl = String.length needle
  and hl = String.length haystack in
  let rec go i = i + nl <= hl && (String.sub haystack i nl = needle || go (i + 1)) in
  nl = 0 || go 0
;;

let voted_id = "c-0ca32143f0b39bebaab0d8e7d7b723c1"
let unvoted_id = "c-5f89fad928ec2ef5b94968bf02460ec9"

let line_of id lines = List.find (contains ~needle:id) lines

let test_a_comment_line_shows_only_its_own_vote () =
  let comments =
    [ comment ~id:voted_id ~author:"analyst" ~content:"voted already"
    ; comment ~id:unvoted_id ~author:"largo" ~content:"not yet voted"
    ]
  in
  let read vote =
    F.format_comment_tree
      ~viewer_vote_of:(fun cid ->
        if String.equal (Board.Comment_id.to_string cid) voted_id then vote else None)
      comments
  in
  let voted vote = line_of voted_id (read vote) in
  Alcotest.(check int)
    "no vote, up and down read differently"
    3
    (List.length
       (List.sort_uniq String.compare
          [ voted None; voted (Some Board.Up); voted (Some Board.Down) ]));
  Alcotest.(check string)
    "a vote on one comment leaves the other line as it was"
    (line_of unvoted_id (F.format_comment_tree comments))
    (line_of unvoted_id (read (Some Board.Up)))
;;

let test_the_post_header_shows_the_readers_vote () =
  let read viewer_vote =
    F.format_post
      ?viewer_vote
      ~replies:0
      ~intake:Board.Takes_comments
      (post ~id:"p-0123456789abcdef0123456789abcdef" ~author:"analyst")
  in
  Alcotest.(check int)
    "no vote, up and down read differently"
    3
    (List.length
       (List.sort_uniq String.compare
          [ read None; read (Some Board.Up); read (Some Board.Down) ]))
;;

let () =
  Alcotest.run
    "board_read_shows_viewer_vote"
    [ ( "viewer vote projection"
      , [ Alcotest.test_case
            "a comment line shows only its own vote"
            `Quick
            test_a_comment_line_shows_only_its_own_vote
        ; Alcotest.test_case
            "the post header shows the reader's vote"
            `Quick
            test_the_post_header_shows_the_readers_vote
        ] )
    ]
;;
