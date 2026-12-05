(** Dashboard [/logs] endpoint JSON builder. *)

type installation_answer =
  { installation : string
  ; unreadable_rows : int
  }
(** One installation's rows read from the daily files, with the count of
    torn rows skipped on the way. *)

val build
  :  ?installation:installation_answer
  -> config:Workspace.config
  -> limit:int
  -> level_filter:string
  -> applied_level:Log.level
  -> min_level:int
  -> module_filter:string
  -> since_seq:int option
  -> before_seq:int option
  -> categories:Log.category_selector list option
  -> exclude_categories:Log.category_selector list option
  -> ring_bounds:Log.Ring.bounds
  -> Log.Ring.entry list
  -> Yojson.Safe.t
(** With [installation] the entries came from the daily JSONL files rather
    than the ring: [source] says so, and [query] gains [installation] and
    [unreadable_rows]. Without it the answer keeps its ring shape. *)
