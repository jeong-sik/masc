module Laws = Studio_arrangement_laws
module Pages = Music_studio_pages
module Store = Music_studio_store

type t = { path : string }

let ( let* ) = Result.bind

let create ~beside =
  { path = Filename.concat (Filename.concat (Filename.dirname beside) "keeper-access") "grants.sqlite3" }

let tables = [
  "CREATE TABLE IF NOT EXISTS grants (project_id TEXT NOT NULL, keeper TEXT NOT NULL, \
   PRIMARY KEY (project_id, keeper)) WITHOUT ROWID";
  "CREATE INDEX IF NOT EXISTS grants_by_keeper ON grants(keeper, project_id)" ]

let count db sql values =
  let* counted = Store.rows db sql values (fun row -> Store.number_at row 0) in
  Store.only counted

let listed { path } ~project ~keeper =
  match Store.read path (fun db ->
      count db "SELECT COUNT(*) FROM grants WHERE project_id = ? AND keeper = ?"
        [ Store.text project; Store.text keeper ]) with
  | Ok (Some found) -> if found > 0 then Laws.Shared else Laws.Not_shared
  | Ok None -> Laws.Not_shared
  | Error (_ : string) -> Laws.Cannot_read

let set { path } ~project ~keeper shared =
  Store.write path ~tables (fun db ->
      let sql = if shared then "INSERT INTO grants(project_id, keeper) VALUES (?, ?) ON CONFLICT DO NOTHING"
        else "DELETE FROM grants WHERE project_id = ? AND keeper = ?" in
      Result.map (fun (_ : int) -> ()) (Store.change db sql [ Store.text project; Store.text keeper ]))

let page { path } ~counted ~listed value offset =
  let page rows total = Pages.Window { rows; offset; total } in
  let* found = Store.read path (fun db ->
      let* total = count db counted [ Store.text value ] in
      let* rows = Store.rows db listed
          [ Store.text value; Store.number Pages.rows_per_page; Store.number offset ]
          (fun row -> Result.map (fun name -> `String name) (Store.text_at row 0)) in
      Ok (page rows total)) in
  Ok (Option.value found ~default:(page [] 0))

let songs_of access ~keeper ~offset =
  page access keeper offset ~counted:"SELECT COUNT(*) FROM grants WHERE keeper = ?"
    ~listed:"SELECT project_id FROM grants WHERE keeper = ? ORDER BY project_id LIMIT ? OFFSET ?"

let keepers_of access ~project ~offset =
  page access project offset ~counted:"SELECT COUNT(*) FROM grants WHERE project_id = ?"
    ~listed:"SELECT keeper FROM grants WHERE project_id = ? ORDER BY keeper LIMIT ? OFFSET ?"
