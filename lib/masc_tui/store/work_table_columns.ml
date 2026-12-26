open Masc_tui_core
module Table = Masc_tui_ui.Table

let column = Table.column

let goals =
  [
    column "phase" ~header:(Say.make ~ko:"단계" ~en:"Phase")
      ~priority:0 ~min_width:10 ~max_width:15 ~weight:2;
    column "goal" ~header:(Say.make ~ko:"목표" ~en:"Goal")
      ~priority:0 ~min_width:14 ~weight:5;
    column "prog" ~header:(Say.make ~ko:"완료/표시" ~en:"Done/Shown")
      ~priority:1 ~min_width:11 ~max_width:16 ~weight:2 ~align:Table.Right;
    column "links" ~header:(Say.make ~ko:"표시" ~en:"Shown")
      ~priority:2 ~min_width:5 ~max_width:8 ~weight:1 ~align:Table.Right;
  ]

(* As wide as the longest value [Format_val.format_age_short] prints for a wait
   under a thousand days, "100d23h": it is whole or it is not drawn. *)
let age =
  column "age" ~header:(Say.make ~ko:"경과" ~en:"Age")
    ~priority:1 ~min_width:7 ~max_width:7 ~weight:1 ~align:Table.Right

let tasks ~by_time_in_state =
  [
    column "st" ~header:(Say.make ~ko:"상태" ~en:"Status")
      ~priority:0 ~min_width:10 ~max_width:15 ~weight:2;
  ]
  @ (if by_time_in_state then [ age ] else [])
  @ [
      column "title" ~header:(Say.make ~ko:"작업" ~en:"Task")
        ~priority:0 ~min_width:16 ~weight:5;
      column "who" ~header:(Say.make ~ko:"담당" ~en:"Assignee")
        ~priority:1 ~min_width:10 ~max_width:18 ~weight:2;
      column "goal" ~header:(Say.make ~ko:"목표" ~en:"Goal")
        ~priority:2 ~min_width:8 ~max_width:14 ~weight:1;
    ]

let schedules =
  [
    column "st" ~header:(Say.make ~ko:"상태" ~en:"Status")
      ~priority:0 ~min_width:9 ~max_width:13 ~weight:1;
    column "target" ~header:(Say.make ~ko:"Keeper/대상" ~en:"Keeper")
      ~priority:0 ~min_width:12 ~max_width:20 ~weight:2;
    column "due" ~header:(Say.make ~ko:"예정 시각" ~en:"Due time")
      ~priority:0 ~min_width:16 ~max_width:26 ~weight:3;
    column "rec" ~header:(Say.make ~ko:"주기" ~en:"Recurrence")
      ~priority:2 ~min_width:10 ~max_width:18 ~weight:2;
    column "wake" ~header:(Say.make ~ko:"최근 회차" ~en:"Latest run")
      ~priority:1 ~min_width:14 ~max_width:26 ~weight:3;
    column "out" ~header:(Say.make ~ko:"출력 요약" ~en:"Output Summary")
      ~priority:3 ~min_width:14 ~weight:4;
  ]

let harness =
  [
    column "verdict" ~header:(Say.make ~ko:"판정" ~en:"Verdict")
      ~priority:0 ~min_width:7 ~max_width:10 ~weight:1;
    column "task" ~header:(Say.make ~ko:"작업" ~en:"Task")
      ~priority:0 ~min_width:14 ~weight:3;
    column "agent" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:1 ~min_width:10 ~max_width:16 ~weight:2;
    column "eval" ~header:(Say.make ~ko:"평가기" ~en:"Eval")
      ~priority:2 ~min_width:8 ~max_width:14 ~weight:1;
  ]

let candle_balances =
  [
    column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:0 ~min_width:12 ~max_width:20 ~weight:3;
    column "bar" ~header:(Say.make ~ko:"비중" ~en:"Share")
      ~priority:1 ~min_width:10 ~max_width:16 ~weight:2 ~align:Table.Right;
    column "balance" ~header:(Say.make ~ko:"잔액" ~en:"Balance")
      ~priority:0 ~min_width:9 ~max_width:12 ~weight:2 ~align:Table.Right;
  ]

let candle_events =
  [
    column "seq" ~header:(Say.literal "#")
      ~priority:2 ~min_width:4 ~max_width:5 ~weight:1 ~align:Table.Right;
    column "kind" ~header:(Say.make ~ko:"유형" ~en:"Event")
      ~priority:0 ~min_width:9 ~max_width:12 ~weight:1;
    column "time" ~header:(Say.make ~ko:"시각" ~en:"Time")
      ~priority:3 ~min_width:5 ~max_width:6 ~weight:1 ~align:Table.Right;
    column "detail" ~header:(Say.make ~ko:"세부 내용" ~en:"Detail")
      ~priority:0 ~min_width:16 ~weight:5;
  ]

let past_decisions =
  [
    column "time" ~header:(Say.make ~ko:"시각" ~en:"Time")
      ~priority:1 ~min_width:6 ~max_width:8 ~weight:1 ~align:Table.Right;
    column "kind" ~header:(Say.make ~ko:"결정" ~en:"Decision")
      ~priority:0 ~min_width:12 ~max_width:17 ~weight:2;
    column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:2 ~min_width:10 ~max_width:18 ~weight:2;
    column "summary" ~header:(Say.make ~ko:"요약" ~en:"Summary")
      ~priority:0 ~min_width:14 ~weight:4;
  ]
