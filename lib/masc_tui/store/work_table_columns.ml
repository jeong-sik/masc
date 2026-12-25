open Masc_tui_core
module Table = Masc_tui_ui.Table

let candle_events : Table.column list =
  [
    {
      id = "seq";
      header = Say.literal "#";
      priority = 2;
      min_width = 4;
      max_width = Some 5;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "kind";
      header = Say.make ~ko:"유형" ~en:"Event";
      priority = 0;
      min_width = 9;
      max_width = Some 12;
      weight = 1;
      align = Table.Left;
    };
    {
      id = "time";
      header = Say.make ~ko:"시각" ~en:"Time";
      priority = 3;
      min_width = 5;
      max_width = Some 6;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "detail";
      header = Say.make ~ko:"세부 내용" ~en:"Detail";
      priority = 0;
      min_width = 16;
      max_width = None;
      weight = 5;
      align = Table.Left;
    };
  ]

let past_decisions : Table.column list =
  [
    {
      id = "time";
      header = Say.make ~ko:"시각" ~en:"Time";
      priority = 1;
      min_width = 6;
      max_width = Some 8;
      weight = 1;
      align = Table.Right;
    };
    {
      id = "kind";
      header = Say.make ~ko:"결정" ~en:"Decision";
      priority = 0;
      min_width = 12;
      max_width = Some 17;
      weight = 2;
      align = Table.Left;
    };
    {
      id = "keeper";
      header = Say.make ~ko:"Keeper" ~en:"Keeper";
      priority = 2;
      min_width = 10;
      max_width = Some 18;
      weight = 2;
      align = Table.Left;
    };
    {
      id = "summary";
      header = Say.make ~ko:"요약" ~en:"Summary";
      priority = 0;
      min_width = 14;
      max_width = None;
      weight = 4;
      align = Table.Left;
    };
  ]
