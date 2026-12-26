open Masc_tui_core
module Table = Masc_tui_ui.Table

let column = Table.column

let addon_instances =
  [
    column "addon" ~header:(Say.make ~ko:"Add-on" ~en:"Add-on")
      ~priority:0 ~min_width:14 ~weight:3;
    column "pres" ~header:(Say.make ~ko:"상태" ~en:"Pres")
      ~priority:1 ~min_width:5 ~max_width:8 ~weight:1;
    column "phase" ~header:(Say.make ~ko:"단계" ~en:"Phase")
      ~priority:1 ~min_width:5 ~max_width:9 ~weight:1;
    column "exec" ~header:(Say.make ~ko:"실행" ~en:"Exec")
      ~priority:2 ~min_width:6 ~max_width:10 ~weight:1;
    column "obs" ~header:(Say.make ~ko:"관측/행" ~en:"Obs#/Rows")
      ~priority:2 ~min_width:8 ~max_width:12 ~weight:1 ~align:Table.Right;
    column "decl" ~header:(Say.make ~ko:"선언" ~en:"Decl")
      ~priority:3 ~min_width:7 ~max_width:12 ~weight:1;
  ]

let addon_packages =
  [
    column "kind" ~header:(Say.make ~ko:"유형" ~en:"Kind")
      ~priority:1 ~min_width:4 ~max_width:6 ~weight:1;
    column "cat" ~header:(Say.make ~ko:"분류" ~en:"Category")
      ~priority:1 ~min_width:8 ~max_width:16 ~weight:1;
    column "name" ~header:(Say.make ~ko:"패키지 @ 리비전" ~en:"Package @ Revision")
      ~priority:0 ~min_width:16 ~weight:3;
    column "desc" ~header:(Say.make ~ko:"설명" ~en:"Description")
      ~priority:2 ~min_width:12 ~weight:2;
  ]

let browser_clients =
  [
    column "client" ~header:(Say.make ~ko:"스페이스/클라이언트" ~en:"Space/Client")
      ~priority:0 ~min_width:14 ~weight:3;
    column "browser" ~header:(Say.make ~ko:"브라우저" ~en:"Browser/Ver")
      ~priority:1 ~min_width:10 ~max_width:18 ~weight:2;
    column "presence" ~header:(Say.make ~ko:"존재/소유" ~en:"Pres/Owner")
      ~priority:1 ~min_width:10 ~max_width:16 ~weight:1;
    column "activity" ~header:(Say.make ~ko:"활성 작업" ~en:"Active Actor·Action")
      ~priority:2 ~min_width:12 ~weight:2;
  ]

let browser_tabs =
  [
    column "id" ~header:(Say.literal "#ID")
      ~priority:1 ~min_width:4 ~max_width:6 ~weight:1 ~align:Table.Right;
    column "act" ~header:(Say.literal "●")
      ~priority:1 ~min_width:2 ~max_width:3 ~weight:1 ~align:Table.Center;
    column "origin" ~header:(Say.make ~ko:"출처" ~en:"Origin")
      ~priority:2 ~min_width:5 ~max_width:8 ~weight:1;
    column "title" ~header:(Say.make ~ko:"제목" ~en:"Title")
      ~priority:0 ~min_width:14 ~weight:3;
    column "url" ~header:(Say.literal "URL") ~priority:0 ~min_width:14 ~weight:2;
  ]

let connectors =
  [
    column "st" ~header:(Say.make ~ko:"상태" ~en:"Status")
      ~priority:0 ~min_width:9 ~max_width:14 ~weight:2;
    column "name" ~header:(Say.make ~ko:"커넥터" ~en:"Connector")
      ~priority:0 ~min_width:12 ~weight:3;
    column "ch" ~header:(Say.make ~ko:"대상" ~en:"Target")
      ~priority:1 ~min_width:8 ~max_width:20 ~weight:2;
    column "bind" ~header:(Say.make ~ko:"바인딩" ~en:"Binds")
      ~priority:1 ~min_width:5 ~max_width:7 ~weight:1 ~align:Table.Right;
  ]

let connector_bindings =
  [
    column "name" ~header:(Say.make ~ko:"대상" ~en:"Target")
      ~priority:1 ~min_width:8 ~weight:3;
    column "id" ~header:(Say.literal "ID") ~priority:0 ~min_width:8 ~weight:3;
    column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:0 ~min_width:8 ~weight:2;
    column "stance" ~header:(Say.make ~ko:"반응" ~en:"Stance")
      ~priority:2 ~min_width:10 ~weight:3;
  ]

let mcp_clients =
  [
    column "name" ~header:(Say.make ~ko:"클라이언트" ~en:"Client")
      ~priority:0 ~min_width:12 ~weight:3;
    column "type" ~header:(Say.make ~ko:"유형" ~en:"Type")
      ~priority:1 ~min_width:8 ~max_width:14 ~weight:1;
    column "st" ~header:(Say.make ~ko:"상태" ~en:"Status")
      ~priority:0 ~min_width:7 ~max_width:10 ~weight:1;
    column "keeper" ~header:(Say.make ~ko:"Keeper" ~en:"Keeper")
      ~priority:1 ~min_width:8 ~max_width:16 ~weight:2;
    column "caps" ~header:(Say.literal "Caps")
      ~priority:2 ~min_width:4 ~max_width:6 ~weight:1 ~align:Table.Right;
  ]

let keeper_spend =
  [
    column "entity" ~header:(Say.make ~ko:"조직 / Keeper" ~en:"Organization / Keeper")
      ~priority:0 ~min_width:18 ~weight:3;
    column "spend" ~header:(Say.make ~ko:"비용 (USD)" ~en:"Cost USD")
      ~priority:0 ~min_width:9 ~max_width:12 ~weight:1 ~align:Table.Right;
    column "calls" ~header:(Say.make ~ko:"호출 / 턴" ~en:"Calls/Turns")
      ~priority:2 ~min_width:10 ~max_width:14 ~weight:1 ~align:Table.Right;
    column "cache" ~header:(Say.make ~ko:"캐시%" ~en:"Cache%")
      ~priority:1 ~min_width:7 ~max_width:10 ~weight:1 ~align:Table.Right;
    column "efficiency" ~header:(Say.make ~ko:"비용 효율" ~en:"Cost/Call")
      ~priority:1 ~min_width:14 ~max_width:22 ~weight:2;
  ]
